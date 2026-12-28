import Charts
import ComposableArchitecture
import PortuCore
import PortuUI
import SwiftUI

/// Passive renderer: the series arrive converted from `AssetDetailFeature.State`, loaded off the
/// main actor. Until one has loaded for the shown asset, range and currency the chart area is
/// blank, or says why the load failed.
struct AssetPriceChart: View {
    let assetId: UUID
    let coinGeckoId: String?
    let store: StoreOf<AppFeature>

    var body: some View {
        let request = AssetChartRequest(
            assetID: assetId,
            priceID: coinGeckoId,
            range: store.assetDetail.selectedRange,
            currency: store.selectedCurrency,
            usdToDisplayRate: store.currentUSDToDisplayRate,
            isBackfillEnabled: store.portfolio.settings.isHistoricalBackfillEnabled)
        let chart = store.assetDetail.chart

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Mode", selection: Binding(
                    get: { store.assetDetail.chartMode },
                    set: { store.send(.assetDetail(.chartModeChanged($0))) })) {
                        ForEach(ChartMode.allCases, id: \.self) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 250)
                    .dashboardControl()

                Spacer()

                Picker("Range", selection: Binding(
                    get: { store.assetDetail.selectedRange },
                    set: { store.send(.assetDetail(.timeRangeChanged($0))) })) {
                        ForEach(ChartTimeRange.standard, id: \.self) { r in
                            Text(r.rawValue).tag(r)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 250)
                    .dashboardControl()
            }

            switch store.assetDetail.chartMode {
            case .price:
                // With backfill off or no price ID there is nothing to wait for.
                let readsPrices = request.isBackfillEnabled && request.normalizedPriceID != nil
                priceChart(readsPrices ? chart?.prices(for: request) : [], request: request)
            case .dollarValue:
                valueChart(chart?.values(for: request), request: request)
            case .amount:
                amountChart(chart?.amounts(for: request), request: request)
            }
        }
        // SwiftUI cancels this when the page goes or the request changes, and with it the save
        // subscription, a pending reload and a running load.
        .task(id: request) {
            await store.send(.assetDetail(.chartShown(request))).finish()
        }
    }

    // MARK: - No loaded series

    @ViewBuilder
    private func notLoaded(_ request: AssetChartRequest) -> some View {
        if let failure = store.assetDetail.chartFailure, failure.request == request {
            ContentUnavailableView(
                "Chart Unavailable", systemImage: "exclamationmark.triangle",
                description: Text(failure.message))
                .foregroundStyle(PortuTheme.dashboardSecondaryText)
                .frame(height: 250)
        } else {
            Color.clear
                .frame(height: 250)
        }
    }

    // MARK: - Price chart (from cached historical prices)

    @ViewBuilder
    private func priceChart(_ points: [HistoricalAssetPricePoint]?, request: AssetChartRequest) -> some View {
        if let points {
            if points.isEmpty {
                ContentUnavailableView(
                    "No Price History",
                    systemImage: "chart.line.uptrend.xyaxis",
                    description: Text(AssetDetailFeature.historicalPriceEmptyDescription(
                        coinGeckoId: request.priceID,
                        isHistoricalBackfillEnabled: request.isBackfillEnabled)))
                    .foregroundStyle(PortuTheme.dashboardSecondaryText)
                    .frame(height: 250)
            } else {
                Chart(points, id: \.id) { point in
                    LineMark(
                        x: .value("Date", point.day),
                        y: .value("Price", point.price))
                        .foregroundStyle(PortuTheme.dashboardGold)
                }
                .chartYAxis {
                    AxisMarks(format: .currency(code: request.currency.displayCode).precision(.fractionLength(0 ... 4)))
                }
                .frame(height: 250)
            }
        } else {
            notLoaded(request)
        }
    }

    // MARK: - Value chart (net from AssetSnapshot)

    @ViewBuilder
    private func valueChart(_ points: [ChartDataPoint]?, request: AssetChartRequest) -> some View {
        if let points {
            if points.isEmpty {
                ContentUnavailableView(
                    "No Value Data", systemImage: "chart.line.uptrend.xyaxis",
                    description: Text("Sync your accounts to see value history"))
                    .foregroundStyle(PortuTheme.dashboardSecondaryText)
                    .frame(height: 250)
            } else {
                let isBorrowOnly = points.allSatisfy { $0.grossUSD == 0 && $0.borrowUSD > 0 }

                Chart {
                    ForEach(points) { point in
                        let net = point.grossUSD - point.borrowUSD
                        LineMark(
                            x: .value("Date", point.date),
                            y: .value("Value", net))
                            .foregroundStyle(net < 0 ? PortuTheme.dashboardWarning : PortuTheme.dashboardGold)

                        AreaMark(
                            x: .value("Date", point.date),
                            y: .value("Value", net))
                            .foregroundStyle(
                                .linearGradient(
                                    colors: [
                                        (net < 0 ? Color.red : Color.accentColor).opacity(0.2),
                                        .clear
                                    ],
                                    startPoint: .top, endPoint: .bottom))
                    }
                }
                .chartYAxis {
                    AxisMarks(format: .currency(code: request.currency.displayCode).precision(.fractionLength(0)))
                }
                .frame(height: 250)

                if isBorrowOnly {
                    Text("Debt history — this asset is only borrowed")
                        .font(.caption)
                        .foregroundStyle(PortuTheme.dashboardGold)
                }
            }
        } else {
            notLoaded(request)
        }
    }

    // MARK: - Amount chart (net from AssetSnapshot)

    @ViewBuilder
    private func amountChart(_ points: [ChartDataPoint]?, request: AssetChartRequest) -> some View {
        if let points {
            if points.isEmpty {
                ContentUnavailableView(
                    "No Amount Data", systemImage: "chart.line.uptrend.xyaxis",
                    description: Text("Sync your accounts to see amount history"))
                    .foregroundStyle(PortuTheme.dashboardSecondaryText)
                    .frame(height: 250)
            } else {
                Chart {
                    ForEach(points) { point in
                        let net = point.grossAmount - point.borrowAmount
                        LineMark(x: .value("Date", point.date), y: .value("Amount", net))
                            .foregroundStyle(net < 0 ? PortuTheme.dashboardWarning : PortuTheme.dashboardGold)
                    }
                }
                .frame(height: 250)
            }
        } else {
            notLoaded(request)
        }
    }
}

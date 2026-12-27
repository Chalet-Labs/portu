import Charts
import ComposableArchitecture
import PortuCore
import PortuUI
import SwiftUI

/// Passive renderer: the series arrives converted from `PerformanceFeature.State`, built off the
/// main actor by `PerformanceDataClient`. Without one for the shown account, range and currency
/// the chart area stays blank: nothing has loaded yet, which is not "Insufficient Data".
struct ValueChangeChartMode: View {
    let series: ValueChangeSeries?
    let currencyCode: String
    let store: StoreOf<AppFeature>

    var body: some View {
        // Read here, not in the `Chart` closure, so the body's observation tracks it.
        let showCumulative = store.performance.showCumulative
        let bars = series?.bars ?? []
        VStack(spacing: 8) {
            if series == nil {
                Color.clear
                    .frame(height: 320)
            } else if bars.isEmpty {
                ContentUnavailableView(
                    "Insufficient Data", systemImage: "chart.bar",
                    description: Text("Need at least 2 reliable days for Value Change"))
                    .foregroundStyle(PortuTheme.dashboardSecondaryText)
                    .frame(height: 320)
            } else {
                Chart(bars) { bar in
                    BarMark(
                        x: .value("Date", bar.date, unit: .day),
                        y: .value("Value Change", bar.change))
                        .foregroundStyle(
                            bar.change >= 0
                                ? PortuTheme.dashboardSuccess
                                : PortuTheme.dashboardWarning)

                    if showCumulative {
                        LineMark(
                            x: .value("Date", bar.date, unit: .day),
                            y: .value("Cumulative", bar.cumulative))
                            .foregroundStyle(PortuTheme.dashboardGold)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                }
                .chartYAxis {
                    AxisMarks(format: .currency(code: currencyCode).precision(.fractionLength(0)))
                }
                .frame(height: 320)
            }

            if series?.hasSkippedTransitions == true {
                Label(
                    "Some value-change intervals were omitted because snapshots were incomplete",
                    systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(PortuTheme.dashboardSecondaryText)
            }

            Toggle("Show Cumulative", isOn: Binding(
                get: { store.performance.showCumulative },
                set: { _ in store.send(.performance(.showCumulativeToggled)) }))
                .font(.caption)
                .foregroundStyle(PortuTheme.dashboardSecondaryText)
                .dashboardControl()

            Text("Value Change includes deposits, withdrawals, and transfers; it is not cost-basis P&L.")
                .font(.caption2)
                .foregroundStyle(PortuTheme.dashboardSecondaryText)
        }
    }
}

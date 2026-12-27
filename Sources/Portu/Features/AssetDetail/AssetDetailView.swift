import ComposableArchitecture
import PortuCore
import PortuUI
import SwiftUI

/// One asset, valued here from the portfolio read model (#124): it is a handful of tokens, where a
/// revaluation would have to value every asset's page.
struct AssetDetailView: View {
    let assetId: UUID
    let store: StoreOf<AppFeature>

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let portfolio = store.portfolio.projection {
            if let detail = AssetDetailProjection(assetId: assetId, in: portfolio) {
                content(detail, page: AssetDetailFeature.page(
                    portfolio.context(detail.inputs, prices: store.portfolioPriceInputs, settings: .showAll),
                    asset: detail.asset,
                    labels: detail.labels))
            } else {
                ContentUnavailableView("Asset Not Found", systemImage: "questionmark.circle")
                    .foregroundStyle(PortuTheme.dashboardSecondaryText)
            }
        } else {
            UnvaluedContent(buildError: store.portfolio.buildError)
        }
    }

    private func content(_ detail: AssetDetailProjection, page: AssetDetailPage) -> some View {
        let currencyCode = store.selectedCurrency.displayCode
        return HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: PortuTheme.dashboardContentSpacing) {
                    DashboardPageHeader(detail.asset.name, subtitle: detail.asset.symbol) {
                        Button {
                            dismiss()
                            store.send(.sectionSelected(.allAssets))
                        } label: {
                            Label("Assets", systemImage: "chevron.left")
                        }
                        .dashboardControl()
                    }

                    if let header = page.header, let price = header.price {
                        DashboardCard {
                            HStack(alignment: .firstTextBaseline) {
                                DashboardMetricBlock(
                                    title: "Price",
                                    value: AssetDetailFormat.currency(price, code: currencyCode))
                                Spacer()
                                if let change = header.fraction24h {
                                    HStack(spacing: 4) {
                                        Image(systemName: change >= 0 ? "arrow.up.right" : "arrow.down.right")
                                        Text(AssetDetailFormat.change(change))
                                    }
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(change >= 0 ? PortuTheme.dashboardSuccess : PortuTheme.dashboardWarning)
                                }
                            }
                        }
                    }

                    AssetPriceChart(assetId: assetId, coinGeckoId: page.chartPriceID, store: store)
                        .dashboardCard()
                    AssetHoldingsSummary(holdings: page.holdings, currencyCode: currencyCode)
                        .dashboardCard()
                    AssetPositionsTable(rows: page.rows, currencyCode: currencyCode)
                        .dashboardCard(horizontalPadding: 10, verticalPadding: 10)
                }
                .padding(DashboardStyle.pagePadding)
            }
            .frame(minWidth: 500)
            .layoutPriority(3)
            .background(PortuTheme.dashboardBackground)

            AssetMetadataSidebar(asset: detail.metadata)
                .frame(minWidth: 200, idealWidth: 250, maxWidth: 300)
                .layoutPriority(1)
        }
        .dashboardPage()
    }
}

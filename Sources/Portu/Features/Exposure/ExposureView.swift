import ComposableArchitecture
import Foundation
import PortuCore
import PortuUI
import SwiftUI

struct ExposureView: View {
    let store: StoreOf<AppFeature>

    @Environment(AppState.self) private var appState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ExposureLayout.sectionSpacing) {
                pageHeader
                ExposureContent(store: store)
            }
            .padding(DashboardStyle.pagePadding)
        }
        .background(PortuTheme.dashboardBackground)
        .dashboardPage()
        .background {
            PricePollingDriver(store: store) { $0.portfolio.pages.exposure?.pollingIDs }
        }
        .onDisappear {
            store.send(.stopPricePolling)
        }
    }

    private var pageHeader: some View {
        DashboardPageHeader("Portfolio Exposure") {
            DashboardHeaderSyncActions(
                lastPriceUpdate: store.lastPriceUpdate,
                isSyncing: appState.syncStatus.isSyncing) {
                    appState.onSyncRequested?()
                }
        }
    }
}

/// The summary and both tables from the portfolio read model (#124), dashed before the first build.
struct ExposureContent: View {
    let store: StoreOf<AppFeature>

    var body: some View {
        let pages = store.portfolio.pages
        let data = pages.exposure
        let currencyCode = pages.currencyCode

        VStack(alignment: .leading, spacing: ExposureLayout.sectionSpacing) {
            ExposureSummaryGrid(summary: data?.summary, currencyCode: currencyCode)

            ExposureCategoryTable(entries: data?.categoryEntries, currencyCode: currencyCode)

            ExposureAssetTable(
                entries: data?.assetEntries,
                visibleRowCount: data?.assetRows.count,
                currencyCode: currencyCode)
        }
        .help(data == nil ? OverviewPriceDisplay.unavailableHelp(buildError: store.portfolio.buildError) : "")
    }
}

private enum ExposureLayout {
    static let sectionSpacing: CGFloat = 32
    static let cardSpacing: CGFloat = 12
    static let tableSpacing: CGFloat = 14
    static let tableRowHeight: CGFloat = 30
    static let tableHeaderHeight: CGFloat = 34
    static let tableCornerRadius: CGFloat = 6
    static let tableHorizontalPadding: CGFloat = 12
    static let categoryColumnWidth: CGFloat = 190
    static let exposurePairColumnWidth: CGFloat = 260
    static let spotNetColumnWidth: CGFloat = 160
    static let netExposureColumnWidth: CGFloat = 210
    static let columnSpacing: CGFloat = 12

    /// Below this the table scrolls horizontally; above it the first column absorbs the extra width.
    static var minimumTableWidth: CGFloat {
        categoryColumnWidth + exposurePairColumnWidth + spotNetColumnWidth + netExposureColumnWidth
            + columnSpacing * 3 + tableHorizontalPadding * 2
    }
}

private extension View {
    /// The leading Category / Asset column, flexible so the numeric columns hug the trailing edge.
    func exposureFirstColumn() -> some View {
        frame(minWidth: ExposureLayout.categoryColumnWidth, maxWidth: .infinity, alignment: .leading)
    }
}

private struct ExposureSummaryGrid: View {
    let summary: ExposureSummary?
    let currencyCode: String?

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: ExposureLayout.cardSpacing),
            count: 2)
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: ExposureLayout.cardSpacing) {
            ExposureSummaryCard(title: "Spot total") {
                amount(summary?.totalSpot, color: PortuTheme.dashboardText)
            }

            ExposureSummaryCard(title: "Liabilities") {
                amount(
                    summary?.totalLiabilities,
                    color: (summary?.totalLiabilities ?? 0) > 0 ? PortuTheme.dashboardWarning : PortuTheme.dashboardText)
            }

            ExposureSummaryCard(title: "Net total") {
                amount(summary?.netTotal, color: (summary?.netTotal ?? 0) < 0 ? PortuTheme.dashboardWarning : PortuTheme.dashboardText)
            }

            ExposureSummaryCard(title: "Net exposure (excl. stablecoins)") {
                amount(summary?.netExposure, color: PortuTheme.dashboardGold)
                Text("\(ExposureFormat.percent(summary?.netExposureShare, fractionDigits: 2)) of spot total")
                    .font(.caption2)
                    .foregroundStyle(PortuTheme.dashboardSecondaryText)
            }
        }
    }

    private func amount(_ value: Decimal?, color: Color) -> some View {
        Text(ExposureFormat.currency(value, fractionDigits: 2, currencyCode: currencyCode))
            .font(.system(size: 16, weight: .medium, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
    }
}

private struct ExposureSummaryCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PortuTheme.dashboardText)
                .lineLimit(1)
                .minimumScaleFactor(0.78)

            content

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
        .dashboardCard(horizontalPadding: 14, verticalPadding: 12)
    }
}

private struct ExposureCategoryTable: View {
    let entries: [ExposureTableEntry<CategoryExposure>]?
    let currencyCode: String?

    var body: some View {
        ExposureTableSection(title: "Exposure by asset category") {
            ExposureTableHeader(firstColumnTitle: "Category")

            ExposureTableRows(entries: entries, currencyCode: currencyCode, emptyTitle: "No category exposure") { row, index, currencyCode in
                ExposureCategoryRow(row: row, index: index, currencyCode: currencyCode)
            }
        }
    }
}

private struct ExposureAssetTable: View {
    let entries: [ExposureTableEntry<AssetExposure>]?
    /// The pill counts the visible assets, not the hidden line.
    let visibleRowCount: Int?
    let currencyCode: String?

    var body: some View {
        ExposureTableSection(title: "Exposure by asset") {
            ExposureTableHeader(firstColumnTitle: "Asset")

            ExposureTableRows(entries: entries, currencyCode: currencyCode, emptyTitle: "No asset exposure") { row, index, currencyCode in
                ExposureAssetRow(row: row, index: index, currencyCode: currencyCode)
            }
        } trailing: {
            ExposureCountPill(title: ExposureLabels.assetCountPillTitle, count: visibleRowCount)
        }
    }
}

private struct ExposureTableSection<Content: View, Trailing: View>: View {
    let title: String
    let content: Content
    let trailing: Trailing

    init(
        title: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.content = content()
        self.trailing = trailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ExposureLayout.tableSpacing) {
            HStack(alignment: .center) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(PortuTheme.dashboardText)

                Spacer(minLength: 12)

                trailing
            }

            ScrollView(.horizontal, showsIndicators: false) {
                VStack(spacing: 0) {
                    content
                }
                .containerRelativeFrame(.horizontal, alignment: .leading) { visibleWidth, _ in
                    max(visibleWidth, ExposureLayout.minimumTableWidth)
                }
            }
            .dashboardTable()
            .clipShape(RoundedRectangle(cornerRadius: ExposureLayout.tableCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ExposureLayout.tableCornerRadius, style: .continuous)
                    .stroke(PortuTheme.dashboardStroke, lineWidth: 1))
        }
    }
}

private struct ExposureTableHeader: View {
    let firstColumnTitle: String

    var body: some View {
        HStack(spacing: ExposureLayout.columnSpacing) {
            ExposureHeaderText(firstColumnTitle, width: ExposureLayout.categoryColumnWidth, alignment: .leading)
                .exposureFirstColumn()
            ExposureHeaderText(
                "Spot Assets / Liabilities",
                width: ExposureLayout.exposurePairColumnWidth,
                alignment: .trailing)
            ExposureSortHeader("Spot Net", width: ExposureLayout.spotNetColumnWidth)
            ExposureSortHeader("Net Exposure", width: ExposureLayout.netExposureColumnWidth)
        }
        .padding(.horizontal, ExposureLayout.tableHorizontalPadding)
        .frame(height: ExposureLayout.tableHeaderHeight)
        .background(PortuTheme.dashboardBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(PortuTheme.dashboardStroke)
                .frame(height: 1)
        }
    }
}

private struct ExposureTableRows<Row: ExposureRow, RowView: View>: View {
    let entries: [ExposureTableEntry<Row>]?
    let currencyCode: String?
    let emptyTitle: String
    let rowView: (Row, Int, String) -> RowView

    var body: some View {
        if let entries, let currencyCode {
            // A table whose every row is hidden still has its hidden line.
            if entries.isEmpty {
                ContentUnavailableView(
                    emptyTitle,
                    systemImage: "chart.bar.xaxis",
                    description: Text("Synced balances will appear here."))
                    .foregroundStyle(PortuTheme.dashboardSecondaryText)
                    .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        switch entry {
                        case let .row(row):
                            rowView(row, index, currencyCode)
                        case let .hidden(row):
                            ExposureHiddenTableRow(row: row, index: index, currencyCode: currencyCode)
                        }
                    }
                }
            }
        } else {
            Text(OverviewPriceDisplay.unvaluedPlaceholder)
                .foregroundStyle(PortuTheme.dashboardSecondaryText)
                .frame(maxWidth: .infinity, minHeight: 180)
        }
    }
}

private struct ExposureCategoryRow: View {
    let row: CategoryExposure
    let index: Int
    let currencyCode: String

    var body: some View {
        ExposureTableRow(index: index) {
            Text(row.name)
                .fontWeight(.medium)
                .foregroundStyle(PortuTheme.dashboardText)
                .exposureFirstColumn()

            ExposureSpotLiabilityCell(row: row, currencyCode: currencyCode)
                .frame(width: ExposureLayout.exposurePairColumnWidth, alignment: .trailing)

            ExposureCurrencyCell(value: row.netExposure, fractionDigits: 0, currencyCode: currencyCode)
                .frame(width: ExposureLayout.spotNetColumnWidth, alignment: .trailing)

            ExposureNetExposureCell(row: row, currencyCode: currencyCode)
                .frame(width: ExposureLayout.netExposureColumnWidth, alignment: .trailing)
        }
    }
}

private struct ExposureAssetRow: View {
    let row: AssetExposure
    let index: Int
    let currencyCode: String

    var body: some View {
        ExposureTableRow(index: index) {
            ExposureAssetBadge(symbol: row.symbol, logoURL: row.logoURL)
                .exposureFirstColumn()

            ExposureSpotLiabilityCell(row: row, currencyCode: currencyCode)
                .frame(width: ExposureLayout.exposurePairColumnWidth, alignment: .trailing)

            ExposureCurrencyCell(value: row.netExposure, fractionDigits: 0, currencyCode: currencyCode)
                .frame(width: ExposureLayout.spotNetColumnWidth, alignment: .trailing)

            ExposureNetExposureCell(row: row, currencyCode: currencyCode)
                .frame(width: ExposureLayout.netExposureColumnWidth, alignment: .trailing)
        }
    }
}

/// The hidden-balances line: its cells hold the hidden gross, debt and net, with no ratio. Its
/// amounts are sums of dust, so they show cents (decided 2026-10-13).
private struct ExposureHiddenTableRow: View {
    let row: ExposureHiddenRow
    let index: Int
    let currencyCode: String

    var body: some View {
        ExposureTableRow(index: index) {
            Text(row.title)
                .foregroundStyle(PortuTheme.dashboardSecondaryText)
                .exposureFirstColumn()

            ExposureSpotLiabilityCell(row: row, currencyCode: currencyCode, fractionDigits: 2)
                .frame(width: ExposureLayout.exposurePairColumnWidth, alignment: .trailing)

            ExposureCurrencyCell(value: row.netExposure, fractionDigits: 2, currencyCode: currencyCode)
                .frame(width: ExposureLayout.spotNetColumnWidth, alignment: .trailing)

            ExposureNetExposureCell(row: row, currencyCode: currencyCode, showsShare: false)
                .frame(width: ExposureLayout.netExposureColumnWidth, alignment: .trailing)
        }
    }
}

private struct ExposureTableRow<Content: View>: View {
    let index: Int
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: ExposureLayout.columnSpacing) {
            content
        }
        .padding(.horizontal, ExposureLayout.tableHorizontalPadding)
        .frame(height: ExposureLayout.tableRowHeight)
        .background(index.isMultiple(of: 2) ? Color.clear : PortuTheme.dashboardPanelElevatedBackground.opacity(0.24))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(PortuTheme.dashboardStroke.opacity(0.72))
                .frame(height: 1)
        }
    }
}

private struct ExposureHeaderText: View {
    let title: String
    let width: CGFloat
    let alignment: Alignment

    init(_ title: String, width: CGFloat, alignment: Alignment) {
        self.title = title
        self.width = width
        self.alignment = alignment
    }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(PortuTheme.dashboardSecondaryText)
            .lineLimit(1)
            .frame(width: width, alignment: alignment)
    }
}

private struct ExposureSortHeader: View {
    let title: String
    let width: CGFloat

    init(_ title: String, width: CGFloat) {
        self.title = title
        self.width = width
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8, weight: .bold))
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(PortuTheme.dashboardText)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(PortuTheme.dashboardMutedPanelBackground))
        .frame(width: width, alignment: .trailing)
    }
}

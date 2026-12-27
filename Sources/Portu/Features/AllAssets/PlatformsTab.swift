import ComposableArchitecture
import PortuCore
import PortuUI
import SwiftUI

/// The Platforms tab from the portfolio read model (#124).
struct PlatformsTab: View {
    let store: StoreOf<AppFeature>

    var body: some View {
        let pages = store.portfolio.pages

        if let data = pages.platforms, let currencyCode = pages.currencyCode {
            table(data, currencyCode: currencyCode)
        } else {
            AllAssetsUnvaluedTable(buildError: store.portfolio.buildError)
        }
    }

    private func table(_ data: PlatformsTabData, currencyCode: String) -> some View {
        Table(data.entries) {
            TableColumn("Platform") { entry in
                switch entry {
                case let .row(row):
                    Text(row.name).fontWeight(.medium).foregroundStyle(PortuTheme.dashboardText)
                case let .hidden(line):
                    Text(line.title).foregroundStyle(PortuTheme.dashboardSecondaryText)
                }
            }
            TableColumn("Share %") { entry in
                Text(AllAssetsFormat.share(entry.row?.share ?? entry.hidden?.share))
                    .font(DashboardStyle.monoTableFont)
            }
            TableColumn("# Networks") { entry in Text(entry.row.map { "\($0.networkCount)" } ?? "") }
            TableColumn("# Positions") { entry in Text(entry.row.map { "\($0.positionCount)" } ?? "") }
            TableColumn("Balance") { entry in
                Text(entry.row?.balance ?? entry.hidden?.value ?? 0, format: .currency(code: currencyCode))
                    .font(DashboardStyle.monoTableFont)
            }
        }
        .dashboardTable()
    }
}

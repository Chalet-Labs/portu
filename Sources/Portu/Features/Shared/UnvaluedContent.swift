import PortuUI
import SwiftUI

/// Stands in for a page's content until the first build is valued, and says why when that failed.
struct UnvaluedContent: View {
    let buildError: String?

    var body: some View {
        Text(OverviewPriceDisplay.unvaluedPlaceholder)
            .foregroundStyle(PortuTheme.dashboardSecondaryText)
            .frame(maxWidth: .infinity, minHeight: 280, maxHeight: .infinity)
            .help(OverviewPriceDisplay.unavailableHelp(buildError: buildError))
    }
}

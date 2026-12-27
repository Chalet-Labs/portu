import ComposableArchitecture
import PortuCore

/// Exposure, the All Assets tabs, All Positions and Accounts as one revaluation values them (#124):
/// every page, so a navigation or tab click renders from state.
struct PortfolioPagesOutput: Equatable, Sendable {
    /// The display currency the pages' money is in.
    var currencyCode: String
    var exposure: ExposureDashboardData
    /// Without a search; the tab applies its own.
    var assets: AssetsTabData
    var platforms: PlatformsTabData
    var networks: NetworksTabData
    /// Unfiltered; the page applies its own filter.
    var allPositions: AllPositionsPage
    /// Every account, active or not.
    var accounts: [AccountInput]
}

/// The pages' state, written as `OverviewPanels` is: one observed field each, in place, `nil` until
/// the first revaluation. Never replace the whole value.
@ObservableState
struct PortfolioPages: Equatable {
    var currencyCode: String?
    var exposure: ExposureDashboardData?
    var assets: AssetsTabData?
    var platforms: PlatformsTabData?
    var networks: NetworksTabData?
    var allPositions: AllPositionsPage?
    var accounts: [AccountInput]?

    mutating func update(with output: PortfolioPagesOutput) {
        currencyCode = output.currencyCode
        exposure = output.exposure
        assets = output.assets
        platforms = output.platforms
        networks = output.networks
        allPositions = output.allPositions
        accounts = output.accounts
    }
}

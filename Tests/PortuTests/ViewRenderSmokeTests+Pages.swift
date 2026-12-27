import AppKit
import ComposableArchitecture
import Foundation
@testable import Portu
import PortuCore
import SwiftUI
import Testing

/// Exposure, the All Assets tabs, All Positions and Accounts before the first build, after an empty one, and while a currency
/// switch is being revalued, and what Performance shows of the read model (#124, spec G2, G5, F2, F3).
extension ViewRenderSmokeTests {
    enum Page: CaseIterable {
        case exposure, assets, platforms, networks, allPositions, accounts

        @MainActor @ViewBuilder
        func view(_ store: StoreOf<AppFeature>) -> some View {
            switch self {
            case .exposure: ExposureContent(store: store)
            case .assets: AssetsTab(store: store)
            case .platforms: PlatformsTab(store: store)
            case .networks: NetworksTab(store: store)
            case .allPositions: AllPositionsView(store: store)
            case .accounts: AccountsView(store: store, secretStore: InMemorySecretStore())
            }
        }
    }

    /// Nothing is valued yet, so a page claiming "no assets" would claim an empty portfolio.
    @Test(.renderedTextReadable, arguments: Page.allCases)
    func `a page shows a dash and no empty text before the first build`(_ page: Page) {
        let view = rendered(page, over: OverviewModelWiringTests.appStore())
        let texts = Self.accessibilityLabels(view)

        // Exposure dashes four cards, the asset count and two tables; a tab dashes its table.
        #expect(texts.count { $0 == "—" } == (page == .exposure ? 7 : 1), "\(texts)")
        for empty in ["No category exposure", "No asset exposure", "No assets"] {
            #expect(!texts.contains(empty), "\(texts)")
        }
        #expect(Self.tableView(in: view) == nil, "a table with no row would claim an empty portfolio")
    }

    @Test(.renderedTextReadable, arguments: Page.allCases)
    func `a dashed page carries a failed first build's error`(_ page: Page) {
        let failed = rendered(page, over: OverviewModelWiringTests.appStore(buildError: "store unavailable"))
        let loading = rendered(page, over: OverviewModelWiringTests.appStore())

        // Values are shown, so an older failed rebuild must not call them unavailable.
        let shown = rendered(page, over: OverviewModelWiringTests.appStore(Self.fixtureRevaluation, buildError: "store unavailable"))

        #expect(Self.helpTexts(failed).contains("Portfolio unavailable: store unavailable"))
        #expect(!Self.helpTexts(loading).contains { $0.hasPrefix("Portfolio unavailable") })
        #expect(!Self.helpTexts(shown).contains { $0.hasPrefix("Portfolio unavailable") })
    }

    @Test(.renderedTextReadable, arguments: Page.allCases)
    func `an empty portfolio shows each page's empty state after a build`(_ page: Page) async throws {
        let store = try Self.overviewStore(over: ModelContainerFactory().makeInMemory())
        try await Self.built(store)
        let view = rendered(page, over: store)
        let texts = Self.accessibilityLabels(view)

        switch page {
        case .exposure:
            #expect(texts.contains("No category exposure") && texts.contains("No asset exposure"), "\(texts)")
            #expect(texts.count { $0 == ExposureFormat.currency(0, fractionDigits: 2, currencyCode: "EUR") } == 4, "\(texts)")
        case .assets:
            #expect(texts.contains("No assets"), "\(texts)")
        case .platforms, .networks, .accounts:
            #expect(try Self.tableCells(in: view).isEmpty)
        case .allPositions:
            #expect(!texts.contains("—"), "\(texts)")
            #expect(texts.contains("All, \(AllPositionsFormat.currency(0, code: "EUR"))"), "\(texts)")
        }
    }

    /// The display currency is EUR already, but the values are still the USD revaluation's: they keep
    /// the dollar sign until the EUR ones land.
    @Test(.renderedTextReadable, arguments: Page.allCases)
    func `a page's symbol follows its values, not the selected currency`(_ page: Page) throws {
        let store = OverviewModelWiringTests.appStore(Self.fixtureRevaluation, selectedCurrency: .eur)
        let view = rendered(page, over: store)
        let texts = switch page {
        case .exposure, .assets, .allPositions: Self.accessibilityLabels(view)
        case .platforms, .networks, .accounts: try Self.tableCells(in: view).flatMap(\.self)
        }

        #expect(texts.contains { $0.contains("$") }, "\(texts)")
        #expect(!texts.contains { $0.contains("€") }, "\(texts)")
    }

    /// Before the first build there is nothing to export; an export would write an empty file.
    @Test(.renderedTextReadable) func `the assets export is disabled until the first build`() throws {
        let before = rendered(.assets, over: OverviewModelWiringTests.appStore())
        let after = rendered(.assets, over: OverviewModelWiringTests.appStore(Self.fixtureRevaluation))

        #expect(try #require(Self.control("Export CSV", in: before)).value(forKey: "accessibilityEnabled") as? Bool == false)
        #expect(try #require(Self.control("Export CSV", in: after)).value(forKey: "accessibilityEnabled") as? Bool == true)
    }

    // MARK: - Performance

    /// "Insufficient Data" is a statement about loaded history, not about a load still running.
    @Test(.renderedTextReadable) func `value change claims insufficient data only for a loaded series`() {
        let texts = { (series: ValueChangeSeries?) in
            Self.accessibilityLabels(self.render(ValueChangeChartMode(
                series: series,
                currencyCode: "USD",
                store: OverviewModelWiringTests.appStore())))
        }

        #expect(!texts(nil).contains("Insufficient Data"))
        #expect(texts(nil).contains { $0.hasPrefix("Value Change includes deposits") })
        #expect(texts(ValueChangeSeries(bars: [], hasSkippedTransitions: false)).contains("Insufficient Data"))
    }

    /// The picker offers the active accounts in the projection's order, and before the first build
    /// only "All Accounts".
    @Test func `the performance picker lists the active accounts`() throws {
        let entry = { (name: String, isActive: Bool) in
            PortfolioAccountEntry(
                name: name,
                kind: .wallet,
                exchangeType: nil,
                group: nil,
                lastSyncError: nil,
                analytics: PortfolioAnalyticsAccountInput(
                    id: UUID(), dataSource: .zerion, isActive: isActive, addresses: [], implementations: []))
        }
        var projection = PortfolioProjection.empty
        projection.accounts = [entry("Zebra", true), entry("Closed", false), entry("Alpha", true)]
        let titles = { (projection: PortfolioProjection?) throws -> [String] in
            var state = AppFeature.State(selectedSection: .performance)
            state.portfolio.projection = projection
            let store = StoreOf<AppFeature>(initialState: state) { AppFeature() } withDependencies: {
                $0.continuousClock = TestClock()
            }
            return try #require(Self.popUpButton(in: self.render(PerformanceView(store: store)))).itemTitles
        }

        #expect(try titles(projection) == ["All Accounts", "Zebra", "Alpha"])
        #expect(try titles(nil) == ["All Accounts"])
    }

    private static func popUpButton(in view: NSView) -> NSPopUpButton? {
        (view as? NSPopUpButton) ?? view.subviews.lazy.compactMap(popUpButton(in:)).first
    }

    private func rendered(_ page: Page, over store: StoreOf<AppFeature>) -> NSView {
        let size = CGSize(width: 1400, height: 1600)
        return render(page.view(store).frame(width: size.width, height: size.height), size: size)
    }

    /// The control labelled `label`.
    private static func control(_ label: String, in element: Any) -> NSObject? {
        let object = element as AnyObject
        if accessibilityString("accessibilityLabel", of: object) == label {
            return object as? NSObject
        }
        return (object.accessibilityChildren?() ?? []).lazy.compactMap { control(label, in: $0) }.first
    }

    /// Every tooltip in `element`: the tabs' controls carry their own.
    private static func helpTexts(_ element: Any) -> [String] {
        let object = element as AnyObject
        let help = accessibilityString("accessibilityHelp", of: object)
        return (help.map { [$0] } ?? []) + (object.accessibilityChildren?() ?? []).flatMap(helpTexts)
    }
}

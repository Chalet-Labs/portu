import ComposableArchitecture
import OSLog
import PortuCore
import SwiftData
import SwiftUI

private let tokenSettingsLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.portu.app",
    category: "TokenSettings")

/// The tokens and closes come from the portfolio read model (#124), which follows the store while
/// the dashboard window is open. Everything this page edits stays live, so an edit shows at once.
struct TokenSettingsView: View {
    let store: StoreOf<AppFeature>

    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\PortfolioCategory.sortOrder), SortDescriptor(\PortfolioCategory.name)])
    private var portfolioCategories: [PortfolioCategory]
    @Query(sort: [SortDescriptor(\CategorySymbolRule.normalizedSymbol)])
    private var categoryRules: [CategorySymbolRule]
    @Query(sort: [SortDescriptor(\TokenPricingOverride.updatedAt, order: .reverse)])
    private var overrides: [TokenPricingOverride]
    @Query private var mappings: [TokenIdentityMapping]

    @AppStorage(TokenDashboardSettings.minimumDashboardValueKey)
    private var minimumDashboardValue = NSDecimalNumber(decimal: TokenDashboardSettings.defaultMinimumDashboardValue).doubleValue
    @AppStorage(TokenDashboardSettings.hideUnpricedKey)
    private var hideUnpriced = true
    @AppStorage(TokenDashboardSettings.hideDustKey)
    private var hideDust = true

    @State private var searchText = ""
    @State private var selectedFilter: TokenSettingsFilter = .all
    @State private var saveError: String?

    var body: some View {
        let result = makeResult()

        SettingsPage(tab: .tokens, badge: .autoSave) {
            VStack(alignment: .leading, spacing: 14) {
                SettingsSectionCard(
                    title: "Dashboard Visibility",
                    subtitle: "Set the global minimum value used by exposure, assets, and overview panels.",
                    icon: .dashboardVisibility) {
                        dashboardControls
                    }

                SettingsSectionCard(
                    title: "Token Overrides",
                    subtitle: "Search active tokens and save manual pricing, visibility, or category rules.",
                    icon: .tokenOverrides) {
                        VStack(alignment: .leading, spacing: 14) {
                            filterControls(result: result)
                            tokenTable(result: result)
                        }
                    }

                SettingsInfoCard(
                    title: "Dashboard defaults",
                    message: """
                    Portu hides unpriced and sub-threshold tokens from heavy dashboard views unless a token is \
                    set to always show. Category changes apply to the symbol everywhere.
                    """)
            }
        }
        .alert("Could Not Save Token Setting", isPresented: Binding(
            get: { saveError != nil },
            set: {
                if !$0 {
                    saveError = nil
                }
            })) {
                Button("OK") { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private var settings: TokenDashboardSettings {
        TokenDashboardSettings(
            minimumDashboardValue: Decimal(minimumDashboardValue),
            hideUnpriced: hideUnpriced,
            hideDust: hideDust)
    }

    private var categoryResolver: PortfolioCategoryResolver {
        PortfolioCategoryResolver.live(categories: portfolioCategories, rules: categoryRules)
    }

    /// `nil` before the read model's first build. The plain inputs are valued, not the prepared ones,
    /// which carry the overrides of the last build. No 24h figure is shown, so the live fractions are
    /// not read.
    private func makeResult() -> TokenSettingsResult? {
        guard let portfolio = store.portfolio.projection else { return nil }
        let context = ValuationContext(
            inputs: portfolio.activeTokens.map(\.input),
            overrides: overrides.map(TokenPricingOverrideSnapshot.init),
            mappings: mappings.map(TokenIdentityMappingSnapshot.init),
            settings: settings,
            usdToDisplayRate: store.currentUSDToDisplayRate,
            prices: ValuationPriceInputs(livePricesUSD: store.livePricesUSD, historical: portfolio.historical))
        return TokenSettingsFeature.result(
            context,
            categoryResolver: categoryResolver,
            filter: selectedFilter,
            searchText: searchText,
            currency: store.selectedCurrency,
            limit: TokenSettingsFeature.displayLimit)
    }

    private var dashboardControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Minimum value threshold")
                        .font(.system(size: SettingsMetrics.rowTitleSize, weight: .bold))
                        .foregroundStyle(SettingsDesign.primaryText)
                    Text("Tokens with balances below this value are classified as dust.")
                        .font(.footnote)
                        .foregroundStyle(SettingsDesign.secondaryText)
                }

                Spacer(minLength: 16)

                HStack(spacing: 8) {
                    TextField(
                        "Minimum value",
                        value: $minimumDashboardValue,
                        format: .number.precision(.fractionLength(0 ... 4)))
                        .textFieldStyle(.plain)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SettingsDesign.primaryText)
                        .multilineTextAlignment(.trailing)
                        .settingsInputFrame(height: SettingsMetrics.compactInputHeight)
                        .frame(width: 100)

                    Stepper("", value: $minimumDashboardValue, in: 0 ... 10000, step: 1)
                        .labelsHidden()
                }
            }

            SettingsDivider()

            SettingsSwitchRow(
                title: TokenDashboardSettings.hideDustTitle,
                subtitle: "Automatically hide tokens below the minimum value threshold from heavy views.",
                isOn: $hideDust)

            SettingsSwitchRow(
                title: TokenDashboardSettings.hideUnpricedTitle,
                subtitle: TokenDashboardSettings.hideUnpricedSubtitle,
                isOn: $hideUnpriced)
        }
    }

    private func filterControls(result: TokenSettingsResult?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(SettingsDesign.secondaryText)
                    TextField("Search tokens", text: $searchText)
                        .textFieldStyle(.plain)
                        .foregroundStyle(SettingsDesign.primaryText)
                }
                .settingsInputFrame(height: SettingsMetrics.compactInputHeight)

                Picker("Filter", selection: $selectedFilter) {
                    ForEach(TokenSettingsFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .labelsHidden()
                .frame(width: 190)
            }

            if let result {
                TokenSettingsCountsBar(counts: result.counts)
            }
        }
    }

    @ViewBuilder
    private func tokenTable(result: TokenSettingsResult?) -> some View {
        if let result {
            tokenRows(result: result)
        } else {
            SettingsInlineNotice(
                title: store.portfolio.buildError == nil ? "Tokens load with the dashboard" : "Tokens unavailable",
                message: store.portfolio.buildError ?? "Open the Portu window to list them here.",
                style: .action)
        }
    }

    @ViewBuilder
    private func tokenRows(result: TokenSettingsResult) -> some View {
        if result.rows.isEmpty {
            SettingsInlineNotice(
                title: "No matching tokens",
                message: nil,
                style: .action)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                LazyVStack(spacing: 8) {
                    ForEach(result.rows) { row in
                        TokenSettingsRowView(
                            row: row,
                            categories: portfolioCategories,
                            saveOverride: saveOverride,
                            assignCategory: assignCategory,
                            setIgnored: setIgnored,
                            setAlwaysShow: setAlwaysShow,
                            resetOverride: resetOverride)
                            .id(row.assetId)
                    }
                }

                if result.totalMatches > result.rows.count {
                    Text("Showing \(result.rows.count) of \(result.totalMatches)")
                        .font(.footnote)
                        .foregroundStyle(SettingsDesign.secondaryText)
                        .padding(.top, 4)
                }
            }
        }
    }

    private func saveOverride(
        assetId: UUID,
        manualPriceText: String,
        coinGeckoIdText: String,
        notes: String) {
        let parsed = TokenSettingsFormat.parseManualPrice(manualPriceText)
        if case let .invalid(raw) = parsed {
            saveError = "Could not parse '\(raw)' as a positive price."
            return
        }
        upsertOverride(assetId: assetId) { override in
            override.manualPriceUSD = parsed.value
            override.coinGeckoIdOverride = TokenIdentityMappingFeature.normalizedProviderID(coinGeckoIdText)
            override.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func setIgnored(assetId: UUID, isIgnored: Bool) {
        upsertOverride(assetId: assetId) { override in
            override.isIgnored = isIgnored
        }
    }

    private func setAlwaysShow(assetId: UUID, alwaysShow: Bool) {
        upsertOverride(assetId: assetId) { override in
            override.alwaysShow = alwaysShow
        }
    }

    private func assignCategory(symbol: String, categoryId: UUID) {
        guard let category = portfolioCategories.first(where: { $0.id == categoryId }) else { return }
        do {
            try CategorySymbolRuleWriter.assign(
                symbol: symbol,
                to: category,
                existingRules: categoryRules,
                in: modelContext)
        } catch {
            tokenSettingsLogger.error("Failed to assign category for \(symbol, privacy: .public): \(String(describing: error), privacy: .public)")
            saveError = error.localizedDescription
        }
    }

    private func resetOverride(assetId: UUID) -> Bool {
        do {
            try TokenPricingOverrideWriter.remove(
                assetId: assetId,
                overrides: overrides,
                in: modelContext)
            return true
        } catch {
            tokenSettingsLogger.error("Failed to reset override for \(assetId, privacy: .public): \(String(describing: error), privacy: .public)")
            saveError = error.localizedDescription
            return false
        }
    }

    private func upsertOverride(
        assetId: UUID,
        update: (TokenPricingOverride) -> Void) {
        do {
            try TokenPricingOverrideWriter.upsert(
                assetId: assetId,
                overrides: overrides,
                in: modelContext,
                update: update)
        } catch {
            tokenSettingsLogger.error("Failed to save override for \(assetId, privacy: .public): \(String(describing: error), privacy: .public)")
            saveError = error.localizedDescription
        }
    }
}

private struct TokenSettingsCountsBar: View {
    let counts: TokenSettingsCounts

    var body: some View {
        HStack(spacing: 8) {
            count("All", counts.all)
            count(TokenRowLabels.unpriced, counts.unpriced)
            count("Dust", counts.belowThreshold)
            count(TokenRowLabels.ignored, counts.ignored)
            count(TokenRowLabels.notCounted, counts.notCounted)
            count("Manual", counts.manualPrice)
            count("Mapped", counts.mappedPriceSource)
        }
    }

    private func count(_ title: String, _ value: Int) -> some View {
        HStack(spacing: 5) {
            Text(title)
            Text("\(value)")
                .fontWeight(.bold)
        }
        .font(.caption)
        .foregroundStyle(SettingsDesign.secondaryText)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(
            Capsule()
                .fill(SettingsDesign.subtleCardBackground))
        .overlay(
            Capsule()
                .stroke(SettingsDesign.cardStroke, lineWidth: 1))
    }
}

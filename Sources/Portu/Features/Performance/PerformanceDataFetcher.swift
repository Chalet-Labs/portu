import Foundation
import PortuCore
import SwiftData

/// Everything one load fetched, gathered once so the three shaping paths share it instead of
/// re-querying. Deliberately actor-local and not `Sendable`: `priceRows` holds live rows that
/// must not leave the fetcher.
private struct PerformanceLoadInputs {
    let request: PerformanceDataRequest
    let startDay: Date
    let conversion: CurrencyConversionContext
    let resolver: PortfolioCategoryResolver
    let overrides: [TokenPricingOverrideSnapshot]
    /// The assets ignored now. Every `AssetSnapshot` read leaves them out, old rows included (N2).
    let ignoredAssetIDs: [UUID]
    let mappings: [TokenIdentityMappingSnapshot]
    let visibleAssetIDs: Set<UUID>
    let snapshotRows: [PerformanceSnapshotRow]
    let assets: [PerformanceAssetRow]
    let priceRows: [HistoricalPricePoint]
}

/// Materialises and shapes every Performance screen input on a background `ModelContext`.
///
/// The screen used to run this work inside view bodies via `@Query`, which forced the main
/// thread to fault the whole `AssetSnapshot` table (~12k rows/day) on each render. Every
/// query here is date-predicated — and account-predicated when an account is selected — at
/// SQL level; the one deliberate exception is the limit-1 earliest-row probe.
///
/// Rows are projected into value types before leaving their fetch, so nothing persistent
/// escapes the actor and no relationship is faulted off it.
@ModelActor
actor PerformanceDataFetcher {
    private static let secondsPerDay: TimeInterval = 24 * 60 * 60

    /// Every model a load reads, including `Position` and `Account`, which it reaches only
    /// through a token's relationships. `PerformanceFeature` reloads for saves that touch one
    /// of these and for no others, so a fetch added to this actor has to be listed here too;
    /// `PerformanceReadEntitiesTests` checks the list against the schema and this file.
    static let readEntityNames: Set<String> = {
        let models: [any PersistentModel.Type] = [
            PortfolioCategory.self,
            CategorySymbolRule.self,
            TokenPricingOverride.self,
            TokenIdentityMapping.self,
            Asset.self,
            Account.self,
            Position.self,
            PositionToken.self,
            CurrencyConversionRatePoint.self,
            HistoricalPricePoint.self,
            AssetSnapshot.self,
            PortfolioSnapshot.self,
            AccountSnapshot.self,
            ProviderPortfolioValuePoint.self
        ]
        return Set(models.map { Schema.entityName(for: $0) })
    }()

    func load(_ request: PerformanceDataRequest) throws -> PerformanceDataSnapshot {
        try Task.checkCancellation()
        let inputs = try loadInputs(request)
        try Task.checkCancellation()
        let categoryChart = categoryChartData(inputs)
        try Task.checkCancellation()
        let valueChart = try valueChartData(inputs)
        try Task.checkCancellation()
        let valueChange = try valueChangeData(inputs)
        try Task.checkCancellation()
        let bottomPanel = bottomPanelData(inputs)
        try Task.checkCancellation()
        return PerformanceDataSnapshot(
            categories: inputs.resolver.categories,
            categoryChart: categoryChart,
            valueChart: valueChart,
            valueChange: valueChange,
            bottomPanel: bottomPanel)
    }

    #if DEBUG
        /// Regression probe for the initialization-queue invariant in
        /// `PerformanceDataClient.live`.
        func isExecutingOnMainThread() -> Bool {
            Thread.isMainThread
        }
    #endif

    // MARK: - Fetching

    private func loadInputs(_ request: PerformanceDataRequest) throws -> PerformanceLoadInputs {
        let startDay = HistoricalPriceCalendar.utcStartOfDay(for: request.startDate)
        let resolver = try categoryResolver()
        let overrides = try modelContext.fetch(FetchDescriptor<TokenPricingOverride>())
            .map(TokenPricingOverrideSnapshot.init)
        let ignoredAssetIDs = Array(TokenPricingOverrideFeature.ignoredAssetIds(overrides))
        let mappings = try modelContext.fetch(FetchDescriptor<TokenIdentityMapping>())
            .map(TokenIdentityMappingSnapshot.init)
        let conversion = try conversionContext(request, startDay: startDay)
        let visibleAssetIDs = try dashboardVisibleAssetIDs(
            request,
            overrides: overrides,
            mappings: mappings)
        try Task.checkCancellation()

        // The bottom panel needs snapshot rows only when something is dashboard-visible;
        // the category chart needs them whenever it is the active mode.
        let needsSnapshots = !visibleAssetIDs.isEmpty || request.chartMode == .assets
        let snapshotRows = needsSnapshots
            ? try assetSnapshotRows(accountId: request.accountId, excluding: ignoredAssetIDs, from: startDay)
            : []
        try Task.checkCancellation()
        // The asset table and historical prices only feed backfill-derived output.
        let needsPrices = request.historicalBackfillEnabled
            && (request.chartMode == .value || !visibleAssetIDs.isEmpty)
        let assets = needsPrices ? try assetRows() : []
        let priceRows = needsPrices ? try historicalPriceRows(from: startDay) : []

        return PerformanceLoadInputs(
            request: request,
            startDay: startDay,
            conversion: conversion,
            resolver: resolver,
            overrides: overrides,
            ignoredAssetIDs: ignoredAssetIDs,
            mappings: mappings,
            visibleAssetIDs: visibleAssetIDs,
            snapshotRows: snapshotRows,
            assets: assets,
            priceRows: priceRows)
    }

    /// Mirrors `PortfolioCategoryResolver.live`: an empty category table falls back to
    /// `.defaults`, which keeps the default category buttons rendering on a cold store.
    private func categoryResolver() throws -> PortfolioCategoryResolver {
        let categories = try modelContext.fetch(
            FetchDescriptor<PortfolioCategory>(
                sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.name)]))
        guard !categories.isEmpty else { return .defaults }

        let rules = try modelContext.fetch(
            FetchDescriptor<CategorySymbolRule>(sortBy: [SortDescriptor(\.normalizedSymbol)]))
        return PortfolioCategoryResolver(
            categories: categories.map(PortfolioCategorySnapshot.init),
            rules: rules.compactMap(CategorySymbolRuleSnapshot.init))
    }

    private func assetRows() throws -> [PerformanceAssetRow] {
        try modelContext.fetch(FetchDescriptor<Asset>()).map {
            PerformanceAssetRow(
                id: $0.id,
                name: $0.name,
                symbol: $0.symbol,
                coinGeckoId: $0.coinGeckoId,
                identity: OnchainTokenIdentity(chain: $0.upsertChain, contractAddress: $0.upsertContract))
        }
    }

    private func conversionContext(
        _ request: PerformanceDataRequest,
        startDay: Date) throws -> CurrencyConversionContext {
        let rates = try modelContext.fetch(
            FetchDescriptor<CurrencyConversionRatePoint>(
                predicate: #Predicate<CurrencyConversionRatePoint> { $0.day >= startDay },
                sortBy: [SortDescriptor(\.day)]))
        return CurrencyConversionContext(
            displayCurrency: request.displayCurrency,
            currentUSDToDisplayRate: request.currentUSDToDisplayRate,
            historicalRatePoints: rates)
    }

    private func historicalPriceRows(from startDay: Date) throws -> [HistoricalPricePoint] {
        try modelContext.fetch(
            FetchDescriptor<HistoricalPricePoint>(
                predicate: #Predicate<HistoricalPricePoint> { $0.day >= startDay },
                sortBy: [SortDescriptor(\.day)]))
    }

    /// `AssetSnapshot` rows for the selected scope, without the ignored assets. `upper` defaults
    /// to `.distantFuture` so the windowed (estimate) and open-ended (chart/panel) fetches share
    /// one predicate shape. `ignoredIDs` is an array: the predicate turns it into SQL `NOT IN`.
    private func assetSnapshotRows(
        accountId: UUID?,
        excluding ignoredIDs: [UUID],
        from lower: Date,
        before upper: Date = .distantFuture) throws -> [PerformanceSnapshotRow] {
        let sortBy = [SortDescriptor(\AssetSnapshot.timestamp)]
        guard let accountId else {
            return try modelContext.fetch(
                FetchDescriptor<AssetSnapshot>(
                    predicate: #Predicate<AssetSnapshot> {
                        $0.timestamp >= lower && $0.timestamp < upper && !ignoredIDs.contains($0.assetId)
                    },
                    sortBy: sortBy))
                .map(\.performanceRow)
        }
        return try modelContext.fetch(
            FetchDescriptor<AssetSnapshot>(
                predicate: #Predicate<AssetSnapshot> {
                    $0.accountId == accountId && $0.timestamp >= lower && $0.timestamp < upper
                        && !ignoredIDs.contains($0.assetId)
                },
                sortBy: sortBy))
            .map(\.performanceRow)
    }

    /// The earliest row that is not ignored, skipped inside the fetch so the limit still holds.
    private func earliestAssetSnapshotDate(accountId: UUID?, excluding ignoredIDs: [UUID]) throws -> Date? {
        var descriptor = FetchDescriptor<AssetSnapshot>(
            predicate: #Predicate<AssetSnapshot> { !ignoredIDs.contains($0.assetId) },
            sortBy: [SortDescriptor(\.timestamp, order: .forward)])
        if let accountId {
            descriptor.predicate = #Predicate<AssetSnapshot> {
                $0.accountId == accountId && !ignoredIDs.contains($0.assetId)
            }
        }
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.timestamp
    }

    /// Asset ids that survive dashboard eligibility — the visibility scope shared by the
    /// bottom panel's category changes and price changes.
    private func dashboardVisibleAssetIDs(
        _ request: PerformanceDataRequest,
        overrides: [TokenPricingOverrideSnapshot],
        mappings: [TokenIdentityMappingSnapshot]) throws -> Set<UUID> {
        let tokens = try modelContext.fetch(FetchDescriptor<PositionToken>())
        // Account scoping traverses PositionToken -> Position -> Account, and `#Predicate`
        // through chained optional relationships is not supported, so it stays in memory.
        let scoped = request.accountId.map { id in
            tokens.filter { $0.position?.account?.id == id }
        } ?? tokens
        // Its own fetch: on 1 and 2 January the year-to-date range, which `priceRows` covers, starts
        // after the first day of this window.
        let historical = try request.historicalBackfillEnabled
            ? HistoricalMarketPricesFeature.prices(
                from: historicalPriceRows(from: MarketPrices.closeWindowStart(now: request.asOf)),
                isBackfillEnabled: true,
                now: request.asOf)
            : .empty
        let context = ValuationContext(
            inputs: ValuationInput.activeAccounts(scoped),
            overrides: overrides,
            mappings: mappings,
            settings: request.dashboardSettings,
            usdToDisplayRate: request.currentUSDToDisplayRate,
            prices: ValuationPriceInputs(livePricesUSD: request.livePricesUSD, historical: historical))
        return PerformanceDataShaping.visibleAssetIDs(context)
    }

    // MARK: - Category chart

    private func categoryChartData(
        _ inputs: PerformanceLoadInputs) -> PerformanceCategoryChartCache {
        guard inputs.request.chartMode == .assets else { return .empty }
        return PerformanceCategoryChartCache(
            entries: PerformanceDataShaping.categoryEntries(
                rows: inputs.snapshotRows,
                from: inputs.request.startDate,
                resolver: inputs.resolver),
            conversionContext: inputs.conversion)
    }

    // MARK: - Bottom panel

    private func bottomPanelData(_ inputs: PerformanceLoadInputs) -> PerformanceBottomPanelData {
        guard !inputs.visibleAssetIDs.isEmpty else { return .empty }

        let changeEntries = PerformanceDataShaping.categoryEntries(
            rows: inputs.snapshotRows,
            from: inputs.request.startDate,
            visibleAssetIDs: inputs.visibleAssetIDs,
            resolver: inputs.resolver)
        return PerformanceBottomPanelData(
            categoryChanges: PerformanceFeature.computeCategoryChanges(
                entries: changeEntries,
                visibleAssetIDs: inputs.visibleAssetIDs,
                conversionContext: inputs.conversion),
            priceChanges: priceChanges(inputs))
    }

    private func priceChanges(_ inputs: PerformanceLoadInputs) -> [AssetPricePeriodChange] {
        guard inputs.request.historicalBackfillEnabled else { return [] }

        let holdings = PerformanceDataShaping
            .estimateEntries(
                rows: inputs.snapshotRows,
                overrides: inputs.overrides,
                assets: inputs.assets)
            .filter { inputs.visibleAssetIDs.contains($0.assetId) }
        guard !holdings.isEmpty else { return [] }

        let heldRows = PerformanceFeature.historicalPriceEntriesForHeldAssets(
            rows: PerformanceDataShaping.mergedHistoricalPriceEntries(
                from: inputs.priceRows,
                displayCurrency: inputs.request.displayCurrency,
                context: inputs.conversion),
            holdings: holdings,
            startDate: inputs.request.startDate,
            accountId: inputs.request.accountId,
            isHistoricalBackfillEnabled: true)
        let changes = PerformanceFeature.applyAssetDisplayNames(
            changes: PerformanceFeature.computeHistoricalPriceChanges(rows: heldRows),
            namesByHistoricalPriceID: PerformanceDataShaping.assetNames(
                assets: inputs.assets,
                overrides: inputs.overrides,
                mappings: inputs.mappings))
        return PerformanceDataShaping.orderedPriceChanges(changes)
    }

    // MARK: - Value chart

    private func valueChartData(_ inputs: PerformanceLoadInputs) throws -> PerformanceValueChartData {
        guard inputs.request.chartMode == .value else { return .empty }

        let request = inputs.request
        let local = try localObservations(request)
        let provider = try providerValuePoints(request)
        let merged = ProviderPortfolioHistory.merge(
            provider: provider,
            local: local,
            selectedAccountID: request.accountId,
            startDate: request.startDate)
        let retained = ProviderPortfolioHistory.retainedProviderPoints(
            provider,
            local: local,
            selectedAccountID: request.accountId,
            startDate: request.startDate)
        let converted = ProviderPortfolioHistory.convertProviderHistory(
            retained,
            mergeContext: ProviderHistoryMergeContext(
                local: local,
                selectedAccountID: request.accountId,
                startDate: request.startDate),
            currency: request.displayCurrency,
            historicalRatesByDay: inputs.conversion.historicalUSDToDisplayRatesByDay)
        let points = PerformanceDataShaping.valueChartPoints(
            merged: merged,
            converted: converted.points,
            conversion: inputs.conversion)
        let rendered = ProviderPortfolioHistory.renderedProviderPoints(
            for: retained,
            renderedTimestamps: Set(converted.points.map(\.timestamp)))

        return try PerformanceValueChartData(
            points: points,
            estimatedPoints: ProviderPortfolioHistory.estimatesOutsideProviderCoverage(
                estimatedPoints(inputs, local: local),
                providerDates: points.compactMap { $0.source == .zerion ? $0.date : nil }),
            providerDisclosure: ProviderPortfolioHistory.disclosure(for: rendered),
            historicalFXUnavailableBefore: converted.historicalFXUnavailableBefore,
            hasRetainedProviderPoints: !retained.isEmpty,
            hasConvertedProviderPoints: !converted.points.isEmpty)
    }

    /// The scope's recorded totals from the start date on, oldest first.
    private func recordedObservations(_ request: PerformanceDataRequest) throws -> [LocalPortfolioValueObservation] {
        let startDate = request.startDate
        guard let accountId = request.accountId else {
            return try modelContext.fetch(
                FetchDescriptor<PortfolioSnapshot>(
                    predicate: #Predicate<PortfolioSnapshot> { $0.timestamp >= startDate },
                    sortBy: [SortDescriptor(\.timestamp)]))
                .map(LocalPortfolioValueObservation.init)
        }
        return try modelContext.fetch(
            FetchDescriptor<AccountSnapshot>(
                predicate: #Predicate<AccountSnapshot> { $0.accountId == accountId && $0.timestamp >= startDate },
                sortBy: [SortDescriptor(\.timestamp)]))
            .map(LocalPortfolioValueObservation.init)
    }

    /// The recorded totals the value chart merges with the provider's history.
    ///
    /// `ProviderPortfolioHistory` derives the local-authority day from the *globally* earliest
    /// fresh row, not from the visible window, so a separate limit-1 probe re-introduces that
    /// row when it predates the window. Without it the authority day would move forward and
    /// provider points that local data already supersedes would be retained. The probe row is
    /// always outside the range, so `merge`'s trailing `startDate` filter drops it again.
    private func localObservations(_ request: PerformanceDataRequest) throws -> [LocalPortfolioValueObservation] {
        var observations = try recordedObservations(request)
        guard let accountId = request.accountId else { return observations }

        var probe = FetchDescriptor<AccountSnapshot>(
            predicate: #Predicate<AccountSnapshot> { $0.accountId == accountId && $0.isFresh },
            sortBy: [SortDescriptor(\.timestamp, order: .forward)])
        probe.fetchLimit = 1
        if let earliest = try modelContext.fetch(probe).first, earliest.timestamp < request.startDate {
            observations.insert(LocalPortfolioValueObservation(earliest), at: 0)
        }
        return observations
    }

    /// Only the rows of the range: the value chart's authority probe would add a bar.
    private func valueChangeData(_ inputs: PerformanceLoadInputs) throws -> PerformanceValueChangeData? {
        guard inputs.request.chartMode == .valueChange else { return nil }
        return try PerformanceValueChangeData(
            request: inputs.request,
            recorded: recordedObservations(inputs.request),
            conversion: inputs.conversion)
    }

    /// Persisted provider history stays the value-chart source, so cold entry still renders
    /// and an unresolved analytics scope still gates provider data out entirely.
    private func providerValuePoints(
        _ request: PerformanceDataRequest) throws -> [ProviderPortfolioValueDTO] {
        guard
            let accountId = request.accountId,
            let fingerprint = request.analyticsScopeFingerprint
        else { return [] }

        let startDate = request.startDate
        return try modelContext.fetch(
            FetchDescriptor<ProviderPortfolioValuePoint>(
                predicate: #Predicate<ProviderPortfolioValuePoint> {
                    $0.accountID == accountId
                        && $0.scopeFingerprint == fingerprint
                        && $0.timestamp >= startDate
                },
                sortBy: [SortDescriptor(\.timestamp)]))
            .map {
                ProviderPortfolioValueDTO(
                    timestamp: $0.timestamp,
                    usdValue: $0.usdValue,
                    provider: $0.provider,
                    coverage: $0.coverage)
            }
    }

    /// The first local point the value chart draws in this scope, even before the range: any
    /// `PortfolioSnapshot` globally; for an account, the first fresh row (`merge`'s authority day),
    /// which `localObservations` already re-inserts when it predates the range, so it is reused.
    private func firstRecordedDate(_ request: PerformanceDataRequest, local: [LocalPortfolioValueObservation]) throws -> Date? {
        guard request.accountId == nil else { return local.filter(\.isFresh).map(\.timestamp).min() }
        var probe = FetchDescriptor<PortfolioSnapshot>(sortBy: [SortDescriptor(\.timestamp, order: .forward)])
        probe.fetchLimit = 1
        return try modelContext.fetch(probe).first?.timestamp
    }

    /// Holdings and the price filter (so the reference close) stay on the first non-ignored asset
    /// batch; the points end at the first recorded point when that comes earlier (U7).
    private func estimatedPoints(_ inputs: PerformanceLoadInputs, local: [LocalPortfolioValueObservation]) throws -> [HistoricalPortfolioValuePoint] {
        let request = inputs.request
        guard
            request.historicalBackfillEnabled,
            let firstRealSnapshotDate = try earliestAssetSnapshotDate(
                accountId: request.accountId,
                excluding: inputs.ignoredAssetIDs)
        else { return [] }
        let estimateEndDate = try HistoricalPortfolioEstimator.estimateEndDate(
            holdingsDate: firstRealSnapshotDate,
            firstRecordedDate: firstRecordedDate(request, local: local))
        // An end before the range leaves the window [startDay, utcStartOfDay(end)) empty.
        guard estimateEndDate >= request.startDate else { return [] }

        let firstDay = HistoricalPriceCalendar.utcStartOfDay(for: firstRealSnapshotDate)
        let dayRows = try assetSnapshotRows(
            accountId: request.accountId,
            excluding: inputs.ignoredAssetIDs,
            from: firstDay,
            before: firstDay.addingTimeInterval(Self.secondsPerDay))
        let holdings = PerformanceFeature.earliestEstimateHoldings(
            snapshots: PerformanceDataShaping.estimateEntries(
                rows: dayRows,
                overrides: inputs.overrides,
                assets: inputs.assets),
            firstRealSnapshotDate: firstRealSnapshotDate,
            accountId: request.accountId)
        guard !holdings.isEmpty else { return [] }

        let prices = inputs.priceRows.compactMap { row -> HistoricalPriceEntry? in
            guard
                row.fiatCurrency == .usd,
                row.day >= inputs.startDay,
                row.day < firstRealSnapshotDate
            else {
                return nil
            }
            return HistoricalPriceEntry(coinGeckoId: row.coinGeckoId, day: row.day, usdPrice: row.usdPrice)
        }
        return HistoricalPortfolioEstimator.estimatedValues(
            holdings: holdings,
            prices: prices,
            startDate: request.startDate,
            firstRealSnapshotDate: firstRealSnapshotDate,
            endDate: estimateEndDate,
            accountId: request.accountId)
            .map { inputs.conversion.convertUSDPoint($0) }
    }
}

import Foundation
import PortuCore
import SwiftData

// swiftformat:disable redundantSendable

/// What Asset Detail's chart is loaded for. A change to any of it starts a new load.
struct AssetChartRequest: Equatable, Sendable {
    var assetID: UUID
    var priceID: String?
    var range: ChartTimeRange
    var currency: FiatCurrency
    var usdToDisplayRate: Decimal
    var isBackfillEnabled: Bool

    /// The ID the price rows are stored under, or `nil` when the asset has no usable one.
    var normalizedPriceID: String? {
        TokenIdentityMappingFeature.normalizedHistoricalPriceID(priceID)
    }
}

/// One load's three series, so a mode change only re-renders.
struct AssetChartData: Equatable, Sendable {
    var prices: [HistoricalAssetPricePoint]
    /// `amounts` with its money converted to the display currency.
    var values: [ChartDataPoint]
    /// The daily aggregate of the recorded snapshots, its money in USD.
    var amounts: [ChartDataPoint]

    static let empty = AssetChartData(prices: [], values: [], amounts: [])
}

/// The loaded series with the request they were loaded for. Each is shown only for a request it
/// belongs to; `nil` means that nothing has loaded for it yet. A new rate or backfill flag keeps
/// the series on screen until its own load lands.
struct AssetChart: Equatable, Sendable {
    let request: AssetChartRequest
    let data: AssetChartData

    func prices(for shown: AssetChartRequest) -> [HistoricalAssetPricePoint]? {
        // A load with backfill off read no price, so its empty series says nothing about the history.
        guard matches(shown), request.normalizedPriceID == shown.normalizedPriceID, request.isBackfillEnabled else { return nil }
        return data.prices
    }

    func values(for shown: AssetChartRequest) -> [ChartDataPoint]? {
        matches(shown) ? data.values : nil
    }

    func amounts(for shown: AssetChartRequest) -> [ChartDataPoint]? {
        matches(shown) ? data.amounts : nil
    }

    private func matches(_ shown: AssetChartRequest) -> Bool {
        request.assetID == shown.assetID && request.range == shown.range && request.currency == shown.currency
    }
}

/// Why the load for `request` failed.
struct AssetChartFailure: Equatable, Sendable {
    let request: AssetChartRequest
    let message: String
}

extension PerformanceDataFetcher {
    /// The entities whose saves reload Asset Detail's chart: the three it reads, and
    /// `PortfolioSnapshot`. A sync prunes old snapshots with a batch delete, which no save reports,
    /// and then saves a `PortfolioSnapshot`.
    static let assetChartEntityNames: Set<String> = [
        "AssetSnapshot",
        "HistoricalPricePoint",
        "CurrencyConversionRatePoint",
        "PortfolioSnapshot"
    ]

    /// Asset Detail's chart series as of `now`, which sets the range's start and the day that
    /// converts at the live rate.
    func loadAssetChart(_ request: AssetChartRequest, now: Date) throws -> AssetChartData {
        try Task.checkCancellation()
        let startDate = request.range.startDate(at: now)
        let conversion = try assetChartConversion(request, now: now)
        try Task.checkCancellation()
        let amounts = try AssetDetailFeature.aggregateSnapshots(
            entries: assetChartEntries(assetID: request.assetID, from: startDate))
        try Task.checkCancellation()
        return try AssetChartData(
            prices: assetChartPrices(request, from: startDate, conversion: conversion, now: now),
            values: AssetDetailFeature.convertedValueChartPoints(amounts, conversionContext: conversion, today: now),
            amounts: amounts)
    }

    /// Rates from the widest standard range on, whatever range is shown: a local day at the start of
    /// the range can fall on the UTC day before it.
    private func assetChartConversion(_ request: AssetChartRequest, now: Date) throws -> CurrencyConversionContext {
        let earliestStart = ChartTimeRange.standard.map { $0.startDate(at: now) }.min() ?? request.range.startDate(at: now)
        let startDay = HistoricalPriceCalendar.utcStartOfDay(for: earliestStart)
        let rates = try modelContext.fetch(
            FetchDescriptor<CurrencyConversionRatePoint>(
                predicate: #Predicate<CurrencyConversionRatePoint> { $0.day >= startDay },
                sortBy: [SortDescriptor(\.day)]))
        return CurrencyConversionContext(
            displayCurrency: request.currency,
            currentUSDToDisplayRate: request.usdToDisplayRate,
            historicalRatePoints: rates)
    }

    private func assetChartEntries(assetID: UUID, from startDate: Date) throws -> [SnapshotEntry] {
        try modelContext.fetch(
            FetchDescriptor<AssetSnapshot>(
                predicate: #Predicate<AssetSnapshot> { $0.assetId == assetID && $0.timestamp >= startDate },
                sortBy: [SortDescriptor(\.timestamp)]))
            .map {
                SnapshotEntry(
                    accountId: $0.accountId,
                    assetId: $0.assetId,
                    timestamp: $0.timestamp,
                    grossUSD: $0.usdValue,
                    borrowUSD: $0.borrowUsdValue,
                    grossAmount: $0.amount,
                    borrowAmount: $0.borrowAmount)
            }
    }

    private func assetChartPrices(
        _ request: AssetChartRequest,
        from startDate: Date,
        conversion: CurrencyConversionContext,
        now: Date) throws -> [HistoricalAssetPricePoint] {
        guard request.isBackfillEnabled, let priceID = request.normalizedPriceID else { return [] }
        let startDay = HistoricalPriceCalendar.utcStartOfDay(for: startDate)
        let rows = try modelContext.fetch(
            FetchDescriptor<HistoricalPricePoint>(
                predicate: #Predicate<HistoricalPricePoint> { $0.coinGeckoId == priceID && $0.day >= startDay },
                sortBy: [SortDescriptor(\.day)]))
        return AssetDetailFeature.historicalPricePoints(
            rows,
            startDate: startDate,
            displayCurrency: request.currency,
            conversionContext: conversion,
            today: now)
    }
}

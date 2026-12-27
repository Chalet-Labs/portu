import Foundation
import PortuCore

// swiftformat:disable redundantSendable

struct ValueChangeObservation: Equatable, Sendable {
    let date: Date
    let value: Decimal
    let isReliable: Bool
}

/// Consecutive observed portfolio-value change. This is not cost-basis P&L.
struct ValueChangeBar: Identifiable, Equatable, Sendable {
    let id: Date
    let date: Date
    let change: Decimal
    let cumulative: Decimal
}

struct ValueChangeSeries: Equatable, Sendable {
    let bars: [ValueChangeBar]
    let hasSkippedTransitions: Bool
}

/// A loaded Value Change series with what it was loaded for, so that a failed or late load never
/// shows one account's bars under another's name.
struct PerformanceValueChangeData: Equatable, Sendable {
    let accountId: UUID?
    let range: ChartTimeRange
    let displayCurrency: FiatCurrency
    let series: ValueChangeSeries
}

extension PerformanceValueChangeData {
    /// `recorded` holds the scope's totals from the request's start date on, in USD.
    init(
        request: PerformanceDataRequest,
        recorded: [LocalPortfolioValueObservation],
        conversion: CurrencyConversionContext) {
        let daily = PerformanceFeature.lastValueChangeObservationPerDay(recorded.map {
            ValueChangeObservation(date: $0.timestamp, value: $0.usdValue, isReliable: $0.isFresh)
        })
        self.init(
            accountId: request.accountId,
            range: request.range,
            displayCurrency: request.displayCurrency,
            series: PerformanceFeature.computeValueChangeSeries(from: daily, conversionContext: conversion))
    }
}

extension LocalPortfolioValueObservation {
    init(_ snapshot: PortfolioSnapshot) {
        self.init(timestamp: snapshot.timestamp, usdValue: snapshot.totalValue, isFresh: !snapshot.isPartial)
    }

    init(_ snapshot: AccountSnapshot) {
        self.init(timestamp: snapshot.timestamp, usdValue: snapshot.totalValue, isFresh: snapshot.isFresh)
    }
}

extension PerformanceFeature.State {
    /// The loaded series, only while it belongs to the selected account and range and to `currency`.
    func valueChangeSeries(in currency: FiatCurrency) -> ValueChangeSeries? {
        guard
            let valueChange,
            valueChange.accountId == selectedAccountId,
            valueChange.range == selectedRange,
            valueChange.displayCurrency == currency
        else { return nil }
        return valueChange.series
    }
}

extension PerformanceFeature {
    static func lastValueChangeObservationPerDay(
        _ observations: [ValueChangeObservation]) -> [ValueChangeObservation] {
        var latestByDay: [Date: ValueChangeObservation] = [:]
        for observation in observations {
            let day = utcStartOfDay(for: observation.date)
            if let existing = latestByDay[day], existing.date >= observation.date {
                continue
            }
            latestByDay[day] = observation
        }
        return latestByDay.values.sorted { $0.date < $1.date }
    }

    /// Compute consecutive observed value changes with cumulative totals.
    static func computeValueChangeSeries(
        from observations: [ValueChangeObservation]) -> ValueChangeSeries {
        guard observations.count >= 2 else {
            return ValueChangeSeries(bars: [], hasSkippedTransitions: false)
        }
        var result: [ValueChangeBar] = []
        var cumulative: Decimal = 0
        var hasSkippedTransitions = false
        for index in 1 ..< observations.count {
            let previous = observations[index - 1]
            let current = observations[index]
            guard previous.isReliable, current.isReliable else {
                hasSkippedTransitions = true
                continue
            }
            let change = current.value - previous.value
            cumulative += change
            result.append(ValueChangeBar(
                id: current.date,
                date: current.date,
                change: change,
                cumulative: cumulative))
        }
        return ValueChangeSeries(
            bars: result,
            hasSkippedTransitions: hasSkippedTransitions)
    }

    static func computeValueChangeBars(
        from observations: [ValueChangeObservation]) -> [ValueChangeBar] {
        computeValueChangeSeries(from: observations).bars
    }

    static func computeValueChangeBars(
        from dailyValues: [(Date, Decimal)]) -> [ValueChangeBar] {
        computeValueChangeBars(from: dailyValues.map {
            ValueChangeObservation(date: $0.0, value: $0.1, isReliable: true)
        })
    }

    static func computeValueChangeBars(
        from observations: [ValueChangeObservation],
        conversionContext: CurrencyConversionContext) -> [ValueChangeBar] {
        computeValueChangeSeries(
            from: observations,
            conversionContext: conversionContext).bars
    }

    static func computeValueChangeSeries(
        from observations: [ValueChangeObservation],
        conversionContext: CurrencyConversionContext) -> ValueChangeSeries {
        let converted = observations.map { observation in
            ValueChangeObservation(
                date: observation.date,
                value: conversionContext.convertUSDValue(observation.value, on: observation.date),
                isReliable: observation.isReliable)
        }
        return computeValueChangeSeries(from: converted)
    }

    static func computeValueChangeBars(
        from dailyValues: [(Date, Decimal)],
        conversionContext: CurrencyConversionContext) -> [ValueChangeBar] {
        computeValueChangeBars(
            from: dailyValues.map {
                ValueChangeObservation(date: $0.0, value: $0.1, isReliable: true)
            },
            conversionContext: conversionContext)
    }
}

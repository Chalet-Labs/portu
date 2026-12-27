import Foundation
@testable import Portu
import PortuCore
import Testing

struct AssetPriceChartTests {
    @Test func `effective historical coin gecko id prefers onchain key when identity exists`() {
        let assetId = UUID()
        let identity = OnchainTokenIdentity(chain: .base, contractAddress: "0xLocal")

        let effectiveID = AssetDetailFeature.effectiveHistoricalCoinGeckoID(
            assetCoinGeckoId: "old-id",
            onchainIdentity: identity,
            override: TokenPricingOverrideSnapshot(
                assetId: assetId,
                coinGeckoIdOverride: " New-ID "))

        // Must match the cache key in HistoricalPriceBackfillFeature.addCandidate.
        #expect(effectiveID == identity.historicalPriceID)
    }

    @Test func `effective historical coin gecko id prefers override when no onchain identity`() {
        let assetId = UUID()

        let effectiveID = AssetDetailFeature.effectiveHistoricalCoinGeckoID(
            assetCoinGeckoId: "old-id",
            onchainIdentity: nil,
            override: TokenPricingOverrideSnapshot(
                assetId: assetId,
                coinGeckoIdOverride: " New-ID "))

        #expect(effectiveID == "new-id")
    }

    @Test func `effective historical coin gecko id falls back to asset id`() {
        let effectiveID = AssetDetailFeature.effectiveHistoricalCoinGeckoID(
            assetCoinGeckoId: " Bitcoin ",
            onchainIdentity: nil,
            override: nil)

        #expect(effectiveID == "bitcoin")
    }

    @Test func `effective historical coin gecko id falls back to onchain key for onchain assets`() {
        let identity = OnchainTokenIdentity(chain: .base, contractAddress: "0xLocal")

        let effectiveID = AssetDetailFeature.effectiveHistoricalCoinGeckoID(
            assetCoinGeckoId: nil,
            onchainIdentity: identity,
            override: nil)

        #expect(effectiveID == identity.historicalPriceID)
    }

    @Test func `historical price points include boundary utc day when range start has time component`() {
        let day = Date(timeIntervalSince1970: 1_704_067_200)
        let rows = [
            HistoricalPricePoint(
                coinGeckoId: "bitcoin",
                day: day.addingTimeInterval(-86400),
                usdPrice: 39000),
            HistoricalPricePoint(
                coinGeckoId: "bitcoin",
                day: day,
                usdPrice: 40000)
        ]

        let points = AssetDetailFeature.historicalPricePoints(
            rows,
            startDate: day.addingTimeInterval(12 * 3600),
            displayCurrency: .usd,
            conversionContext: .usd,
            isHistoricalBackfillEnabled: true)

        #expect(points == [HistoricalAssetPricePoint(day: day, price: 40000)])
    }

    @Test func `historical price points prefer selected currency and convert usd fallback`() throws {
        let dayOne = Date(timeIntervalSince1970: 1_704_067_200)
        let dayTwo = dayOne.addingTimeInterval(86400)
        let rows = [
            HistoricalPricePoint(
                coinGeckoId: "bitcoin",
                day: dayOne,
                currency: .usd,
                price: 100),
            HistoricalPricePoint(
                coinGeckoId: "bitcoin",
                day: dayOne,
                currency: .eur,
                price: 92),
            HistoricalPricePoint(
                coinGeckoId: "bitcoin",
                day: dayTwo,
                currency: .usd,
                price: 110),
            HistoricalPricePoint(
                coinGeckoId: "bitcoin",
                day: dayTwo,
                currency: .chf,
                price: 95)
        ]
        let context = try CurrencyConversionContext(
            displayCurrency: .eur,
            currentUSDToDisplayRate: 1,
            historicalUSDToDisplayRatesByDay: [
                dayOne: #require(Decimal(string: "0.91")),
                dayTwo: #require(Decimal(string: "0.9"))
            ])

        let points = AssetDetailFeature.historicalPricePoints(
            rows,
            startDate: dayOne,
            displayCurrency: .eur,
            conversionContext: context,
            isHistoricalBackfillEnabled: true)

        #expect(points.map(\.price) == [92, 99])
        #expect(points.map(\.day) == [dayOne, dayTwo])
    }

    @Test func `historical price points prefer the row with the latest fetchedAt on duplicate same currency rows`() {
        let day = Date(timeIntervalSince1970: 1_704_067_200)
        let olderFetch = day
        let newerFetch = day.addingTimeInterval(3600)

        let staleRow = HistoricalPricePoint(
            coinGeckoId: "bitcoin",
            day: day,
            currency: .eur,
            price: 90,
            fetchedAt: olderFetch)
        let freshRow = HistoricalPricePoint(
            coinGeckoId: "bitcoin",
            day: day,
            currency: .eur,
            price: 92,
            fetchedAt: newerFetch)

        let points = AssetDetailFeature.historicalPricePoints(
            [staleRow, freshRow],
            startDate: day,
            displayCurrency: .eur,
            conversionContext: .usd,
            isHistoricalBackfillEnabled: true)

        #expect(points.map(\.price) == [92])
    }

    @Test func `value chart points are converted with each point day rate before rendering`() throws {
        let dayOne = Date(timeIntervalSince1970: 1_704_067_200)
        let dayTwo = dayOne.addingTimeInterval(86400)
        let points = [
            ChartDataPoint(
                date: dayOne,
                grossUSD: 100,
                borrowUSD: 10,
                grossAmount: 2,
                borrowAmount: 0),
            ChartDataPoint(
                date: dayTwo,
                grossUSD: 200,
                borrowUSD: 20,
                grossAmount: 3,
                borrowAmount: 1)
        ]
        let context = try CurrencyConversionContext(
            displayCurrency: .chf,
            currentUSDToDisplayRate: 1,
            historicalUSDToDisplayRatesByDay: [
                dayOne: #require(Decimal(string: "0.8")),
                dayTwo: #require(Decimal(string: "0.85"))
            ])

        let converted = AssetDetailFeature.convertedValueChartPoints(
            points,
            conversionContext: context)

        #expect(converted.map(\.grossUSD) == [80, 170])
        #expect(converted.map(\.borrowUSD) == [8, 17])
        #expect(converted.map(\.grossAmount) == [2, 3])
        #expect(converted.map(\.borrowAmount) == [0, 1])
    }

    @Test func `price empty state prompts to enable backfill when disabled`() {
        let description = AssetDetailFeature.historicalPriceEmptyDescription(
            coinGeckoId: "bitcoin",
            isHistoricalBackfillEnabled: false)

        #expect(description == "Enable historical price backfill in Settings")
    }

    @Test func `price empty state prompts for coin gecko id when missing`() {
        let description = AssetDetailFeature.historicalPriceEmptyDescription(
            coinGeckoId: " ",
            isHistoricalBackfillEnabled: true)

        #expect(description == "Set a CoinGecko ID override in Settings")
    }

    @Test func `price empty state prompts to run cache when enabled and mapped`() {
        let description = AssetDetailFeature.historicalPriceEmptyDescription(
            coinGeckoId: "bitcoin",
            isHistoricalBackfillEnabled: true)

        #expect(description == "Run historical price cache from Settings")
    }
}

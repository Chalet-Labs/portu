import Foundation
import PortuCore

enum HistoricalMarketPricesFeature {
    /// The USD closes and consecutive-day fractions of the stored rows. No currency or rate goes in:
    /// non-USD rows are dropped, never converted. With backfill disabled no row is read.
    static func prices(
        from rows: [HistoricalPricePoint],
        isBackfillEnabled: Bool,
        now: Date) -> HistoricalMarketPrices {
        guard isBackfillEnabled else { return .empty }
        return HistoricalMarketPrices(
            closeRows: rows.map(HistoricalCloseRow.init),
            isBackfillEnabled: true,
            now: now)
    }
}

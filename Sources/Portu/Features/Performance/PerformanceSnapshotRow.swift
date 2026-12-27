import Foundation
import PortuCore

// swiftformat:disable redundantSendable

/// Value projection of one `AssetSnapshot` row. Rows are converted at the fetch boundary so
/// every aggregation step operates on values only: no persistent model escapes the
/// fetcher, and no lazily-faulted property is ever read off the actor.
struct PerformanceSnapshotRow: Equatable, Sendable {
    var accountId: UUID
    var assetId: UUID
    var timestamp: Date
    var symbol: String
    var category: AssetCategory
    var amount: Decimal
    var usdValue: Decimal
    var borrowAmount: Decimal
    var borrowUsdValue: Decimal
}

extension AssetSnapshot {
    /// Value projection taken inside the fetching actor, before the row can be handed off.
    var performanceRow: PerformanceSnapshotRow {
        PerformanceSnapshotRow(
            accountId: accountId,
            assetId: assetId,
            timestamp: timestamp,
            symbol: symbol,
            category: category,
            amount: amount,
            usdValue: usdValue,
            borrowAmount: borrowAmount,
            borrowUsdValue: borrowUsdValue)
    }
}

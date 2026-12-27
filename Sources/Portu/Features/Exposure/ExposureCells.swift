import PortuUI
import SwiftUI

struct ExposureSpotLiabilityCell<Row: ExposureRow>: View {
    let row: Row
    let currencyCode: String
    var fractionDigits = 0

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Text(ExposureFormat.currency(row.spotAssets, fractionDigits: fractionDigits, currencyCode: currencyCode))
                .foregroundStyle(PortuTheme.dashboardText)
            Text("/")
                .foregroundStyle(PortuTheme.dashboardSecondaryText)
            // Liabilities show positive, in the warning colour (A2, decided 2026-10-13).
            Text(ExposureFormat.currency(row.liabilities, fractionDigits: fractionDigits, currencyCode: currencyCode))
                .foregroundStyle(row.liabilities > 0 ? PortuTheme.dashboardWarning : PortuTheme.dashboardSecondaryText)
        }
        .font(DashboardStyle.monoTableFont)
    }
}

struct ExposureCurrencyCell: View {
    let value: Decimal
    let fractionDigits: Int
    let currencyCode: String

    var body: some View {
        Text(ExposureFormat.currency(value, fractionDigits: fractionDigits, currencyCode: currencyCode))
            .font(DashboardStyle.monoTableFont)
            .foregroundStyle(value < 0 ? PortuTheme.dashboardWarning : PortuTheme.dashboardText)
    }
}

struct ExposureNetExposureCell<Row: ExposureRow>: View {
    let row: Row
    let currencyCode: String
    var showsShare = true

    var body: some View {
        HStack(spacing: 14) {
            Spacer(minLength: 0)
            Text(ExposureFormat.currency(row.netExposure, fractionDigits: 2, currencyCode: currencyCode))
                .font(DashboardStyle.monoTableFont)
                .foregroundStyle(row.netExposure < 0 ? PortuTheme.dashboardWarning : PortuTheme.dashboardGold)
                .lineLimit(1)
            Text(showsShare ? ExposureFormat.percent(row.shareOfSpot, fractionDigits: 1) : "")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(PortuTheme.dashboardSecondaryText)
                .frame(width: 46, alignment: .trailing)
        }
    }
}

struct ExposureAssetBadge: View {
    let symbol: String
    let logoURL: String?

    var body: some View {
        HStack(spacing: 7) {
            ExposureAssetLogo(symbol: symbol, logoURL: logoURL)
                .frame(width: 15, height: 15)

            Text(symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PortuTheme.dashboardText)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(PortuTheme.dashboardMutedPanelBackground.opacity(0.78)))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(PortuTheme.dashboardStroke, lineWidth: 1))
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct ExposureAssetLogo: View {
    let symbol: String
    let logoURL: String?

    var body: some View {
        AssetLogoView(symbol: symbol, logoURL: logoURL)
    }
}

struct ExposureCountPill: View {
    let title: String
    /// `nil` shows "—".
    let count: Int?

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .foregroundStyle(PortuTheme.dashboardText)
            Text(count.map { "\($0)" } ?? OverviewPriceDisplay.unvaluedPlaceholder)
                .fontWeight(.bold)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(PortuTheme.dashboardGoldMuted.opacity(0.45)))
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(PortuTheme.dashboardMutedPanelBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(PortuTheme.dashboardMutedStroke, lineWidth: 1))
    }
}

enum ExposureFormat {
    private static let locale = Locale(identifier: "en_US_POSIX")

    static func currency(_ value: Decimal, fractionDigits: Int, currencyCode: String = "USD") -> String {
        let isNegative = value < 0
        let absoluteValue = isNegative ? -value : value
        let prefix = isNegative ? "- " : ""
        return "\(prefix)\(currencyPrefix(currencyCode)) \(number(absoluteValue, fractionDigits: fractionDigits))"
    }

    /// `nil`, before the read model's first build, shows "—".
    static func currency(_ value: Decimal?, fractionDigits: Int, currencyCode: String?) -> String {
        guard let value, let currencyCode else { return OverviewPriceDisplay.unvaluedPlaceholder }
        return currency(value, fractionDigits: fractionDigits, currencyCode: currencyCode)
    }

    /// `nil` shows "—".
    static func percent(_ value: Decimal?, fractionDigits: Int) -> String {
        guard let value else { return "—" }
        let percentValue = NSDecimalNumber(decimal: value * 100).doubleValue
        return percentValue.formatted(.number
            .locale(locale)
            .grouping(.never)
            .precision(.fractionLength(fractionDigits))) + "%"
    }

    private static func number(_ value: Decimal, fractionDigits: Int) -> String {
        NSDecimalNumber(decimal: value).doubleValue.formatted(.number
            .locale(locale)
            .grouping(.automatic)
            .precision(.fractionLength(fractionDigits)))
    }

    private static func currencyPrefix(_ currencyCode: String) -> String {
        switch currencyCode.uppercased() {
        case "USD": "$"
        case "EUR": "€"
        case "CHF": "CHF"
        default: currencyCode.uppercased()
        }
    }
}

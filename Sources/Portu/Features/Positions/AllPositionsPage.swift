import Foundation
import PortuCore

/// What the page shows: the type and protocol picked in the sidebar.
struct AllPositionsFilter: Equatable {
    var type: PositionType?
    var protocolFilter: ProtocolFilter = .all

    static let all = AllPositionsFilter()

    func matches(_ card: AllPositionsCard, of type: PositionType) -> Bool {
        (self.type ?? type) == type && protocolFilter.matches(card.protocolId)
    }
}

/// A position's card fields, read from the model once at the boundary.
struct AllPositionsCardInfo: Equatable, Identifiable, Sendable {
    let id: UUID
    let positionType: PositionType
    let protocolId: String?
    let protocolName: String?
    let chain: Chain?
    let healthFactor: Double?
}

/// The page over every active position, money in the display currency.
struct AllPositionsPage: Equatable {
    let sections: [AllPositionsSection]
    let typeOptions: [AllPositionsTypeOption]
    let protocolOptions: [AllPositionsProtocolOption]
    let usdToDisplayRate: Decimal

    /// The page as the sidebar's filter shows it. Sections and cards follow the filter; the sidebar
    /// options cover every active position whatever is selected.
    func matching(_ filter: AllPositionsFilter) -> AllPositionsPage {
        guard filter != .all else { return self }
        return AllPositionsPage(
            sections: sections.compactMap { section in
                let shown = section.cards.filter { filter.matches($0, of: section.type) }
                return shown.isEmpty ? nil : AllPositionsSection(type: section.type, cards: shown, rate: usdToDisplayRate)
            },
            typeOptions: typeOptions,
            protocolOptions: protocolOptions,
            usdToDisplayRate: usdToDisplayRate)
    }
}

struct AllPositionsSection: Equatable, Identifiable {
    let type: PositionType
    let title: String
    /// Σ its cards, summed in USD and converted once.
    let total: Decimal
    let cards: [AllPositionsCard]

    init(type: PositionType, cards: [AllPositionsCard], rate: Decimal) {
        self.type = type
        self.title = AllPositionsFeature.sectionTitle(type)
        self.total = cards.reduce(0) { $0 + $1.grossUSD } * rate - cards.reduce(0) { $0 + $1.debtUSD } * rate
        self.cards = cards
    }

    var id: PositionType {
        type
    }
}

struct AllPositionsCard: Equatable, Identifiable {
    let id: UUID
    let protocolId: String?
    let title: String
    let chain: Chain?
    let healthFactor: Double?
    let grossUSD: Decimal
    let debtUSD: Decimal
    let total: Decimal
    let rows: [AllPositionsRow]
}

/// One token. `value` is the signed contribution of a counted row and the unsigned value of a
/// not-counted one; an unpriced or ignored row has none (U4).
struct AllPositionsRow: Equatable, Identifiable {
    let id: UUID
    let role: TokenRole
    let symbol: String
    let amount: Decimal
    let state: TokenRowState
    let value: Decimal?
}

struct AllPositionsTypeOption: Equatable, Identifiable {
    /// `nil` is "All".
    let type: PositionType?
    let label: String
    let total: Decimal

    var id: String {
        label
    }
}

struct AllPositionsProtocolOption: Equatable, Identifiable {
    let filter: ProtocolFilter
    let name: String
    let total: Decimal

    var id: ProtocolFilter {
        filter
    }
}

enum AllPositionsFormat {
    static func currency(_ value: Decimal, code: String) -> String {
        value.formatted(.currency(code: code))
    }

    static func amount(_ value: Decimal) -> String {
        value.formatted(.number.precision(.fractionLength(2 ... 6)))
    }
}

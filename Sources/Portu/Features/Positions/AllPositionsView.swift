import ComposableArchitecture
import PortuCore
import PortuUI
import SwiftUI

struct AllPositionsView: View {
    let store: StoreOf<AppFeature>

    @State private var filter = AllPositionsFilter.all
    @State private var showAddSheet = false

    var body: some View {
        let pages = store.portfolio.pages
        let currencyCode = pages.currencyCode ?? ""
        let page = pages.allPositions?.matching(filter)
        HSplitView {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PortuTheme.dashboardContentSpacing) {
                    DashboardPageHeader("All Positions") {
                        Button {
                            showAddSheet = true
                        } label: {
                            Label("Add Position", systemImage: "plus")
                        }
                        .dashboardControl()
                    }

                    if page == nil {
                        UnvaluedContent(buildError: store.portfolio.buildError)
                    }

                    ForEach(page?.sections ?? []) { section in
                        Section {
                            ForEach(section.cards) { card in
                                PositionGroupView(card: card, currencyCode: currencyCode)
                            }
                        } header: {
                            HStack {
                                Text(section.title)
                                    .font(DashboardStyle.sectionTitleFont)
                                    .foregroundStyle(PortuTheme.dashboardText)
                                Spacer()
                                Text(AllPositionsFormat.currency(section.total, code: currencyCode))
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(PortuTheme.dashboardSecondaryText)
                            }
                            .padding(.top, 4)
                        }
                    }
                }
                .padding(DashboardStyle.pagePadding)
            }
            .frame(minWidth: 500)
            .sheet(isPresented: $showAddSheet) {
                AddPositionSheet()
                    .environment(\.colorScheme, .dark)
            }

            if let page {
                PositionFilterSidebar(
                    typeOptions: page.typeOptions,
                    protocolOptions: page.protocolOptions,
                    currencyCode: currencyCode,
                    selectedType: $filter.type,
                    selectedProtocol: $filter.protocolFilter)
                    .frame(minWidth: 200, idealWidth: 250, maxWidth: 300)
            }
        }
        .dashboardPage()
    }
}

# Views on the Read Model

## What

Every remaining dashboard screen renders from the portfolio read model (#123) instead
of querying and valuing the store in its own `body`. The views become thin renderers of
reducer state, and the per-view pipelines (`ValuationSources`, `OverviewCategorySource`,
the in-view `@Query`s, `ActivePortfolioProvider`, `HistoricalPricesProvider`) are deleted
once their last reader moves.

Issue: #124 (epic #116). Type: **Refactor**. Every rendered value stays as it is on
master after #122. The only differences are the launch transient from #123 ("—" until the
first build) and three timing points, all PR 1:

- the chart's month window moves at each chart rebuild (every sync's snapshot save and every
  UTC midnight), not at every render;
- the chart's "today" (the day converted at the live rate) moves at UTC midnight;
- the panels' recent-window closes move at UTC midnight, as the headline's have since #123,
  not at the next navigation click.

Panels follow a save after the 300 ms debounce and an off-main build (the headline has since
#123), and a watchlist edit shows once the settings echo returns; both settle on master's values.

It ships as three PRs:

1. **The rest of Overview** (this change's first part): summary cards, position tabs,
   top-assets donut, portfolio health, price watchlist and the value chart.
2. **Exposure, All Assets (Assets, Platforms, Networks) and Performance** (this change's
   second part): Performance's price inputs, and its account and Value Change queries.
3. All Positions, Asset Detail, Accounts, Token Settings, then cleanup.

## Why

After #123 only the Sidebar header and the Overview top bar render from the read model.
Every other Overview panel still holds `@Query`s, `ValuationSources` (with its own
`@Query`s, `@AppStorage`s and `AppState`) and `OverviewCategorySource`, and values the
whole portfolio on the main thread in its `body`: on every price tick, every save and
every settings change. On #116 the Overview tick still shows two ~480 ms Microhangs after
#123, and navigating into Overview 761–876 ms. The value chart queries every
`PortfolioSnapshot` ever recorded, unpredicated, and filters to one month in its body.

## Decisions (PR 1)

Each is listed so it can be vetoed in review.

1. **The #144 seams stay the presentation functions.** `OverviewSummaryCardsFeature.cards`,
   `OverviewPositionProjection.tab`, `OverviewFeature.topAssets`, `watchlistRows`,
   `watchlistSuggestions` and `PortfolioHealthFeature.health` already take a
   `ValuationContext` and are spec'd against #122's fixtures. They keep their specs.
   What moves is who builds their context: `PortfolioValuator.compute`, once per
   revaluation, off the main thread, from the projection.
2. **Two input sets, each valued once per revaluation.** The holdings (active positions in
   fetch order, then their tokens) feed the headline, the cards and the tabs; the active
   tokens (every token in fetch order) feed polling, the watchlist, the donut and health.
   Those are today's inputs and orders, so labels that take a row's first token stay as
   they are. The context is memoized, so every seam over a set shares one valuation, and
   the tabs filter it (`PortfolioValuation.restricted`) instead of valuing their subset
   again.
3. **One category resolver.** The active tokens are categorized with the store's rules,
   not the defaults. Polling and the watchlist read no category, so their output is
   unchanged; the donut and health already used the store's rules.
4. **Live 24h fractions everywhere.** Each set is valued with the live fractions merged
   over the historical ones. Cards, donut, health and polling read no 24h figure, so their
   output is unchanged.
5. **All tabs and both donut modes per revaluation.** A tab or mode click re-renders from
   stored state with no round trip. The selection stays view `@State`: it is
   presentation, not data. Health's "show all" stays in `PortfolioHealthFeature.State`.
6. **Per-panel state.** `valued` keeps only the headline, its currency and the polling
   IDs. The panels' outputs live in a nested observable `overview` state, one field per
   panel plus the currency code, each written in place and only when it changed. A tick
   that leaves a panel's output equal doesn't re-render it, and a panel never re-renders
   because the headline moved.
7. **The whole value chart moves into the read model** (decided 2026-10-22 by the user,
   beyond the issue's "snapshot series"). A separate `PortfolioValueChartProjector`
   (its own `@ModelActor`, model context and creation queue, so the headline never waits
   behind it) builds the month of snapshots, the month of FX rate rows for every quote
   currency and the USD estimated segment. A failed snapshot or rate fetch keeps the chart
   already shown, or retries after 30 s when there is none, and the chart's dash carries its
   own error; a failed estimate fetch draws no estimate. Both are logged. The chart is
   converted to the display currency off the main thread on a new chart source, a currency or
   rate change, every UTC midnight and a reopened window, never on a price tick.
8. **The watchlist writes through the reducer.** The Add and Remove buttons send an action
   that persists through `DashboardSettingsClient` (a locked read-modify-write on today's
   key). UserDefaults stays the one source of truth: the settings stream's echo updates
   the state and revalues, as the `@AppStorage` write did.
9. **Before the first build** each panel shows "—" with the unavailable help, like the top
   bar. After a build with nothing to show, each panel shows its empty text as today.

## Scope (PR 1)

### In scope
- `PortfolioValuation.restricted` in PortuCore.
- Projection fields: active tokens, categories, position metadata, watchlist candidates.
- The value-chart projector, its triggers, its conversion and its signpost.
- The valuator's Overview outputs and the per-panel state.
- The watchlist actions and client methods.
- The six Overview views on the read model, and deleting the per-view Overview path
  (`ValuationSources+Overview`, `OverviewCategorySource`, `ValuationContext.activePortfolio`,
  `ValuationContext.restricted(to:)`, `OverviewPositionProjection.inputs(from:)`,
  `PortfolioValueChartEstimateFetcher`). `OverviewAssetCandidate.fromAssets` stays: the
  projector calls it, off the main actor.

### Out of scope
- PR 2 and PR 3 screens; `ValuationSources` itself stays until PR 3.
- Polling ownership (#101), deleting `AppState` (#125).

## Architecture (after PR 1)

```text
SwiftData store
  ├─ PortfolioProjector (@ModelActor)            build → PortfolioProjection
  └─ PortfolioValueChartProjector (@ModelActor)  build → PortfolioValueChartSource
        ▼
AppFeature
  ├─ prices, rate, currency                       (unchanged owners)
  └─ portfolio: PortfolioFeature.State
        projection?, settings, valued? (headline, currency, polling IDs)
        overview (per-panel fields)                ← PortfolioValuator, off main, per tick
        valueChartSource?, valueChart?             ← conversion, off main, on rate/currency/day
        ▼
SidebarPortfolioHeader, OverviewTopBar, OverviewSummaryCards, OverviewPositionTabs,
TopAssetsDonut, PortfolioHealthPanel, PriceWatchlist, PortfolioValueChart
```

## Decisions (PR 2)

1. **The seams stay the presentation functions.** `ExposureFeature.dashboard`,
   `AllAssetsFeature.assets`, `platforms` and `networks` move from the view bodies into
   `PortfolioValuator.compute`, over the active tokens' shared valuation. None reads a 24h
   figure, and Platforms and Networks read no category, so the live fractions and the store's
   category rules leave their output as it was.
2. **Every page on every revaluation.** Exposure and the three tabs are valued whichever page
   is shown, so a navigation click renders from state. They add lists over a valuation that
   already exists. The cost is measured on Release before the PR opens, against master in the
   same session. Above twice master's time per tick, first share the asset list that Exposure
   and Assets both build, then value only the shown page.
3. **One observed field per page**, in a nested `pages` state written like PR 1's panels. It
   carries its own currency code, so a page reads nothing named for Overview. `valued` holds one
   too, but changes with the live 24h fractions, which no page shows. Exposure's cells take the
   code as a parameter instead of reading `AppState`, so values and symbol change together.
4. **The search moves out of the seam.** The valuator values the Assets tab without a search;
   `AssetsTabData.matching(_:)` applies it in the view. Sorting, the search text and the CSV
   export stay in the view layer.
5. **Performance's closes come from its loader, not the reducer** (differs from the issue's
   text). The issue asks for the reducer's historical book. That book is rebuilt 300 ms after a
   save plus the build time, and Performance reloads 300 ms after the same save, so a reload
   could read the closes from before the save and nothing would reload it again. The off-main
   `PerformanceDataFetcher` reads the close window from the store in the load itself, through
   `HistoricalMarketPricesFeature.prices`. Live prices still come from the reducer's book.
6. **All four remaining Performance queries move** (decided 2026-12-27 by the user, beyond the
   issue's "price inputs"). The accounts, with what the wallet analytics scope needs, come from
   the projection. The Value Change series comes from the loader, as the other charts do. It is
   tagged with the account, range and currency it was loaded for and shown only for those, so a
   failed or late load never puts one account's bars under another's name.
7. **Performance's settings come from the reducer**, not four `@AppStorage` copies.
8. **One polling driver type.** Overview's becomes `PricePollingDriver`, which takes the store and
   a closure that reads the IDs, called in the driver's own body. Each page mounts its own and
   keeps its own stop on disappear, as today. Polling stays owned by the views until #101.
9. **Performance follows saves before it loads.** The first load after each entry waits until the
   save subscription is installed. The Value Change queries saw every save; a load that started
   first could miss one.

### Timing differences (PR 2)

- Exposure and All Assets show "—" until the first build and follow a save after the 300 ms
  debounce and an off-main build, as Overview does since PR 1.
- Their historical closes follow the read model's: the window moves at UTC midnight instead of at
  the next navigation click, and a backfill toggle shows once its rebuild lands. If that rebuild
  fails, the previous closes stay.
- A currency switch shows on Exposure and All Assets once its revaluation lands, values and
  symbol together.
- The account picker and the wallet analytics scope follow an account edit the same way.
- Performance's close window is taken at each load, not at the last navigation click.
- The Value Change chart loads with the page: its window starts at the load and it follows a save
  after the page's 300 ms debounce. Until a series for the shown account, range and currency has
  loaded, the chart area is blank. A rate refresh keeps the bars until its load lands.

## Scope (PR 2)

### In scope
- Projection: `accounts` becomes a list in fetch order with the analytics inputs, replacing the
  dictionary only a test reads. The projector fetches `WalletAddress`.
- The valuator's Exposure and All Assets outputs and the per-page state.
- `ExposureView`, `ExposureCells`, `AssetsTab`, `PlatformsTab`, `NetworksTab`, `PerformanceView`
  and `ValueChangeChartMode` without a query, app storage or `ValuationSources`.
- Deleting `ValuationSources+Exposure`, `ValuationSources+AllAssets`,
  `ValuationSources.activeAccounts`, `PerformanceDataRequest.closesUSD` and the Assets seam's
  search parameter.

### Out of scope
- PR 3's screens. `ValuationSources`, `HistoricalPricesProvider` and
  `ValuationContext.activeAccounts` stay for them.
- #146 and #147, which the issue wanted first (merge order, not blockers). The hidden-line
  entry types stay as they are.

## Risks

| Risk | Mitigation |
|---|---|
| More outputs per tick miss the off-main budget | Each input set valued once; tabs filter. Measured 2026-10-22 on Release with the real store, `PortfolioValuation` signpost (xctrace, same host and session), the price tick and its onchain-fallback tick: master `ad561148` 82 and 65 ms, this change 236 and 375 ms. Still off the main thread, latest wins; the panels' own work used to run on the main thread in `body`. |
| The chart build's first-day `AssetSnapshot` fetch (≈12k rows, #97) delays the headline | Its own actor and queue; spec'd that a chart build held open doesn't delay a holdings build. |
| The chart window and "today" freeze between rebuilds | The chart rebuilds on every snapshot save and at each UTC midnight, and re-converts at each UTC midnight. Listed above with the other timing-only differences. |
| A panel re-renders on every tick through a shared property | Per-panel fields written only when changed; `withObservationTracking` specs per panel. |
| A wrong input set wired to a panel goes unnoticed | The valuator oracle uses a projection whose holdings and active tokens differ in content and order. |
| (PR 2) Four more lists per tick add to the off-main cost | They share the active tokens' valuation. Measured on Release before the PR opens. |
| (PR 2) A projection compares unequal on every build because relationship order varies | Addresses and identities are stored deduplicated and sorted by named keys; spec'd with rows inserted out of order. |
| (PR 2) A stale close decides Performance's visible assets | The loader reads the closes itself, in the same load. |

# Views on the Read Model Behavioral Spec

PR 1 covers Overview, up to S1. PR 2 covers Exposure, All Assets and Performance, from G1 on.

Terms as in `openspec/changes/portfolio-read-model/spec.md`. **Today's seam** means the
#144 presentation function over the context the view built in its body on master.

## Overview outputs

### O1: Content
One revaluation produces, besides the headline and the polling IDs:
- **Summary cards**: `OverviewSummaryCardsFeature.cards` over the holdings, with the
  projection's categories for the majors row label.
- **Position tabs**: `OverviewPositionProjection.tab` for each of the four tabs over the
  holdings and the projection's position metadata.
- **Top assets**: `OverviewFeature.topAssets` for both modes over the active tokens.
- **Health**: `PortfolioHealthFeature.health` over the active tokens.
- **Watchlist rows**: `OverviewFeature.watchlistRows` over the active tokens, the
  projection's watchlist candidates and the watchlist.
- **Currency code**: the display currency the outputs were converted with.

### O2: Equality
For the same store, prices, rate and settings, each output equals today's seam over
today's context: the cards, donut and health without live 24h fractions, the tabs and
watchlist with them. Each input set is valued once and shared; a tab filters the shared
valuation by the tokens it admits, which equals valuing them alone.

### O3: Observation
- Each output is its own observed field, written only when it changed.
- A revaluation whose headline is equal notifies no reader of the headline.
- A change to the live 24h fractions alone notifies the tabs, the watchlist and the
  headline readers, and not the cards, the donut, health or the chart.
- A navigation click, and a failed rebuild while values show, notify no panel.

### O4: Before the first build
Each panel shows "—" with the unavailable help, never its empty text. After a build with
nothing to show, each panel shows today's empty text. Watchlist suggestions are empty
until the first build.

## Value chart

### C1: Source
The chart source holds, as values:
- every `PortfolioSnapshot` from `ChartTimeRange.oneMonth.startDate(at: now)` on, sorted by
  timestamp: ID, timestamp, USD total, partial flag;
- every `CurrencyConversionRatePoint` from that start's UTC day on, for every quote
  currency, sorted by day, then by currency pair (stable, so a day's duplicate rows keep
  fetch order and the latest still wins);
- the USD estimated segment: `PortfolioValueChartFeature.estimatedPoints` over the estimate
  source and the USD price rows in `[chartStartDay, firstRealSnapshotDate)`, sorted by day.
  With backfill off, neither the source nor the prices are fetched and the segment is empty.

It equals what the chart's queries, month filter and estimate task produced on master.

### C2: Build
- Its own `@ModelActor` (`PortfolioValueChartProjector`), created on its own dispatch
  queue; a chart build held open doesn't delay a holdings build.
- Triggers: the dashboard task (after the save subscription is live); a save touching
  `PortfolioSnapshot`, `CurrencyConversionRatePoint`, `AssetSnapshot`,
  `HistoricalPricePoint`, `TokenPricingOverride` or `Asset`, debounced by 300 ms; a
  backfill-flag change; each UTC midnight. The latest build wins.
- A failed snapshot or rate fetch fails the build: the current source stays and the error is
  recorded and logged; with no source yet, the build is retried after 30 s as well as on the
  next trigger. A failed override or price fetch for the estimate yields no estimate, logged.
- An equal source is not stored.
- The `PortfolioValueChartBuild` signpost wraps each build; Debug serves its latest duration as
  `valueChartBuildMs` at `GET /state/portfolio/timings`.

### C3: Conversion
- Through `CurrencyConversionContext`: the live rate for today's UTC day, the historical
  row for earlier days, the live rate where a row is missing.
- Converted off the main thread on a stored source change, a committed currency switch, a
  refreshed rate, each UTC midnight, and the dashboard task with a kept source. Never on a
  price tick. An equal result is not stored.

### C4: Rendering
"—" before the first source, carrying the chart's own build error (never the holdings') as its
tooltip after a failed first build; "No Data" when the month has no snapshot; the dashed segment
and its caption only when the estimate is non-empty.

## Watchlist

### W1: Writes
- Add and Remove persist through `DashboardSettingsClient` with a locked
  read-modify-write on `OverviewWatchlistCoinGeckoIDs`. The reducer state follows the
  settings stream, so two quick edits both persist and the state never reverts.
- Suggestions read the reducer's watchlist and the projection's candidates.

## Structure

### S1: Views
`OverviewSummaryCards`, `OverviewPositionTabs`, `TopAssetsDonut`, `PortfolioHealthPanel`,
`PriceWatchlist` and `PortfolioValueChart` hold a store and no `@Query`, `@AppStorage`,
`Environment`, `ValuationSources`, `OverviewCategorySource` or model context, at any
depth.

## Exposure and All Assets (PR 2)

### G1: Content
One revaluation also produces, over the active tokens and in the display currency:
- **Exposure**: `ExposureFeature.dashboard`, with its polling IDs.
- **Assets**: `AllAssetsFeature.assets`, without a search.
- **Platforms**: `AllAssetsFeature.platforms`, with the projection's protocol names.
- **Networks**: `AllAssetsFeature.networks`.
- **Currency code**: the display currency they were converted with.

### G2: Equality
For the same store, prices, rate and settings, each output equals today's seam over today's
context: without live 24h fractions, Exposure and Assets with the store's category rules,
Platforms and Networks with the default rules. The four totals equal the Overview headline.

### G3: Search
`AssetsTabData.matching(text)` equals what the seam gave for that search: the rows whose symbol
or name contains the text, no hidden line unless the text is empty, and an unchanged total.

### G4: Observation
Each page is its own observed field, written only when it changed. A change to the live 24h
fractions alone, a navigation click, and a failed rebuild while values show notify none.

### G5: Before the first build
Exposure's cards and tables and each tab show "—" with the unavailable help, never their empty
text, and Export CSV is disabled. After a build with nothing to show, each shows today's empty
text.

### G6: Polling
Exposure polls the revaluation's IDs. Polling restarts only when the set changes, an empty set
stops it, and nothing is sent before the first build. Leaving the page stops it.

## Projection additions (PR 2)

### J1: Protocol names
The protocol name of every active position that has one, keyed by position ID.

### J2: Accounts
Every account in fetch order, active or not: ID, name, kind, data source, active flag,
addresses (chain, address) and the onchain identities of its tokens. Addresses and identities
are deduplicated and sorted, so two builds of the same store are equal. A save touching
`WalletAddress` rebuilds the projection.

## Performance (PR 2)

### F1: Closes
A load values eligibility with the live USD prices of its request and the closes in
`MarketPrices.closeWindowStart(now: asOf)`, read from the store in that load. With backfill off
no close is read. A load that follows a save sees that save's closes. A price change of either
kind starts no load.

### F2: Accounts
The picker lists the active accounts in the projection's order. The analytics context, scope
options, fingerprint and task identity equal those built from the account's model. With no
projection yet the picker offers "All Accounts" only.

### F3: Value Change
In Value Change mode the load returns the series that `computeValueChangeSeries` gives over the
last observation per UTC day, from the load's start date on, converted with the load's rates:
the portfolio snapshots (reliable unless partial), or the selected account's (reliable when
fresh). No observation before the start date takes part, the value chart's authority probe
included. In other modes the load returns no series.
- While no series is loaded the chart area is blank at its usual height. "Insufficient Data"
  shows only for a loaded series without bars.
- A failed load keeps the series already shown.

### F4: Settings
The load's display settings and backfill flag are the reducer's. A change to one reloads once.

## Structure (PR 2)

### S2: Views
`AssetsTab`, `PlatformsTab`, `NetworksTab`, `ValueChangeChartMode`, `PerformanceView` and
Exposure's summary and tables hold a store and no `@Query`, `@AppStorage`, `Environment`,
`ValuationSources` or model context, at any depth. `ExposureView` keeps `AppState` for its sync
button only, as `OverviewView` does.

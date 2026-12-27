# Portfolio Read Model Behavioral Spec

## Terms

- **Store**: the app's SwiftData container.
- **Projection**: the `PortfolioProjection` value. It is `Sendable` and `Equatable`, holds no model, and survives deletion of the rows it was built from.
- **Projector**: the read-only `@ModelActor` that builds a projection from the store.
- **Revaluation**: one call of the `PortfolioValuator`, which produces the whole valued output (V2) from the projection, the price inputs, the settings and the watchlist.
- **Price inputs**: `AppFeature.State.livePricesUSD`, `priceChanges24h` and `currentUSDToDisplayRate`, plus the selected currency.
- **Settings**: the dashboard settings (`tokenSettings.minimumDashboardValue`, `tokenSettings.hideUnpriced`, `tokenSettings.hideDust`), the historical-backfill flag (`historicalPriceBackfill.isEnabled`) and the watchlist (`OverviewWatchlistCoinGeckoIDs`), with today's defaults, on today's `UserDefaults` keys, read and observed through the `DashboardSettingsClient`.
- **Prepared input**: a valuation input with the price ID and the override `PortfolioValuation` resolves for it. Both depend only on the override rows, the identity mappings and the asset.

## Projection

### P1: Content
A projection holds:
- **Holdings**: the active accounts' prepared inputs, categorized with the store's category rules (`PortfolioCategoryResolver.live`, which falls back to the defaults when the store has no category).
- **Active tokens**: the active accounts' prepared inputs in token fetch order, categorized with the store's category rules, each carrying its sync-time `usdValue`. Unranked. (#123 shipped them as "polling candidates" with the default rules; #124 switched the resolver, which changes no polling output, and the watchlist, donut and health read them too.)
- **Position groups**: one `AllPositionsCardInfo` per active position, including a position with no token.
- **Asset index**: every asset by ID: symbol, name, legacy category, CoinGecko ID and logo URL, as stored (overrides are not applied).
- **Accounts**: every account in fetch order: ID, name and what Performance's wallet analytics scope reads (#124; shipped by #123 as an index with name, kind and active flag).
- **Overrides and mappings**: every `TokenPricingOverride` and `TokenIdentityMapping` row as its snapshot.
- **Historical book**: the recent-window USD book (P3).
- **Categories**: the resolver's categories, after its empty-store fallback to the defaults (the summary cards' majors label).
- **Position metadata**: one entry per active position: title (protocol name, else account name, else "Wallet"), type and chain (the position tabs).
- **Watchlist candidates**: every asset with a CoinGecko ID, the override's first, in fetch order.

### P2: Order and characterization
- Holdings and position groups equal `ActivePortfolioProjection(positions, categoryResolver:)` over every `Position` in fetch order, with the store's resolver: the same inputs in the same order, and the same cards.
- Active tokens equal `ValuationInput.activeAccounts(tokens, categoryResolver:)` over every `PositionToken` in fetch order with the store's resolver.
- A token with no asset, or whose position or account is gone, is in neither list.
- Preparing changes no value: for any inputs, market, overrides and mappings, `PortfolioValuation(prepared:market:)` over the prepared inputs equals `PortfolioValuation(inputs:market:overrides:mappings:)`.

### P3: Historical book
- It equals `HistoricalMarketPricesFeature.prices(from:isBackfillEnabled:now:)` over the `HistoricalPricePoint` rows whose day is on or after `MarketPrices.closeWindowStart(now:)`, sorted by day then price ID, with the backfill flag and the build time `now`.
- It is USD only: non-USD rows are dropped, never converted. It takes no currency and no rate.
- With backfill disabled it is empty.

### P4: Inactive accounts
- An inactive account's positions and tokens appear in no list of P1 except the account index.

## Building

### B1: Triggers
The projection is rebuilt:
- once when the app launches;
- after a save that touches an entity the projector reads (B3), debounced by 300 ms, so a burst of saves builds once;
- when a dashboard setting or the backfill flag changes (a dashboard-setting change yields an equal projection, since no projection input reads those settings, so it stores nothing and revalues nothing more);
- (the value chart has its own build and triggers: `openspec/changes/views-on-read-model/spec.md` C2.)
- at each UTC midnight, when `MarketPrices.closeWindowStart` moves, with no save needed. A close or a 24h fraction whose day leaves the window leaves the projection then.

It is **not** rebuilt on:
- a live price tick;
- a display-currency switch or a rate refresh, because no projection input depends on them;
- a save that touches only other entities (sync bookkeeping, snapshots, `CurrencyConversionRatePoint`: those rebuild the value chart, not the projection);
- a navigation click;
- a watchlist change.

### B2: Off the main thread
- The projector is created on its own dispatch queue, like `PerformanceDataClient.makeFetcher`, so its model context never runs on the main thread.
- A Debug-only probe on the projector reports whether it executes on the main thread.

### B3: Read entities
`Account`, `WalletAddress` (#124), `Position`, `PositionToken`, `Asset`, `TokenPricingOverride`, `TokenIdentityMapping`, `PortfolioCategory`, `CategorySymbolRule`, `HistoricalPricePoint`.

### B4: Latest build wins
- A new build cancels a build in flight, so an older result never replaces a newer one.
- A build that throws leaves the current projection in place and records its error, which the next build that lands clears. With no projection yet nothing is valued or polled, so the build is retried after 30 s as well as on the next trigger.
- A build equal to the current projection is not stored and triggers no revaluation.

## Valuation

### V1: Triggers
Exactly one revaluation follows each of:
- a USD price update (`pricesReceived`, `onchainFallbackPricesReceived`);
- a stored projection change (B4);
- a display-rate change: a committed currency switch or a refreshed rate;
- a change of a dashboard setting or the watchlist (the watchlist's Add and Remove persist through the settings client, and its echo revalues);
- a reopened window (the task runs again) that kept a projection. Settings may have changed while it was closed, and closing it may have cancelled a valuation, leaving no output or the previous projection's.

A backfill-flag change revalues only through the projection change its rebuild stores, since the valuator never reads the flag.

A price tick never rebuilds the projection (B1). A non-USD price update changes nothing, as today.

### V2: Output
- **Headline**: `OverviewFeature.headline` over the holdings, the overrides and mappings, the live book with the live 24h fractions merged over the historical ones, and the display rate. It is stored with the currency it was valued in.
- **Polling IDs**: `OverviewFeature.pricePollingIDs` over the active tokens, the overrides and mappings, the live book and the historical book, the dashboard settings and the watchlist. The same ranking as today: live value first, ties by first index, the holdings capped at 25, then the watchlist. Valuing with the live fractions and the store's categories changes no polling ID: polling reads neither.
- **Overview panels**: `openspec/changes/views-on-read-model/spec.md` O1–O3.
- Before the first build there is no projection and no valued output: nothing is revalued and nothing is polled.

### V3: Budget
- One revaluation on a Release build with the real store was to take at most 16 ms on the main thread, measured by the `PortfolioValuation` signpost.
- It missed: 30.9 ms and 32.8 ms per tick on 2026-10-22 (branch `f2ef4ca0`, real store). So the named fallback applies: revaluation runs in an off-main effect (its inputs are `Sendable` values), the latest request wins, and the reducer stores only the result (`revalued`). A tick still causes exactly one revaluation and no rebuild.

## Slice

### S1: Sidebar portfolio header and Overview top bar
- Each renders only from `StoreOf<PortfolioFeature>`: no `@Query`, `@AppStorage`, `Environment<AppState>` or `ValuationSources`, at any depth.
- For the same store, prices, rate and settings, each shows the same formatted strings as on master: total, 24h change and 24h percentage, in the display currency.
- Before the first build each shows "—" for the total, the change and the percentage. This launch transient is the one visible difference from master. When the first build failed, the dashed total carries the error as its tooltip.
- A navigation click re-renders neither.

### S2: Polling
- OverviewView starts polling with the reducer's polling IDs, keyed by their set, and stops polling when the set is empty or the view disappears, as today.
- Exposure was unchanged by #123; since #124 it polls the revaluation's IDs the same way.

## Timing

### T1: Signposts
- `PortfolioProjectionBuild` wraps each projector build; `PortfolioValueChartBuild` each value-chart build (#124); `PortfolioValuation` each revaluation.
- In Debug, the debug server serves the most recent duration of each, in milliseconds, at `GET /state/portfolio/timings` (`projectionBuildMs`, `valueChartBuildMs`, `valuationMs`). Before the first interval a duration is `null`.

# Portfolio Management

A Ruby on Rails technical exercise for proposing investment portfolio rebalances.

**The original requirement is solved by `Portfolio#rebalance`.** ActiveRecord persistence and the interactive dashboard are additional features that make the solution easier to inspect, edit, and demonstrate. Neither the algorithm nor the dashboard executes trades or persists suggested orders.

## Original problem

Given a portfolio containing stocks, their latest available prices, and a target allocation, determine which stocks should be bought or sold to match that allocation. Document the reasoning and implementation decisions.

Allocations apply to **current monetary value**, not the number of shares. Two positions with equal quantities can have different weights because their prices differ.

## Scope and technologies

- Ruby and Rails models for the domain and rebalance calculation.
- PostgreSQL and ActiveRecord for persistent holdings, prices, and target allocations.
- Rails controllers, ERB views, and helpers for the demonstration dashboard.
- Turbo for partial page updates and Stimulus for pending-change interaction.
- Propshaft, Importmap, custom CSS, and server-rendered SVG donut charts.
- Minitest, Capybara, and Selenium for model, database constraint, request, and browser tests.
- RuboCop for code style and Brakeman for static security analysis.

There is no separate SPA, JavaScript financial calculation, charting dependency, external quote service, or requirement to run Node.js, Redis, or a job worker for this demo.

### Project versions

| Component | Version / source of truth |
| --- | --- |
| Ruby | **3.2.0**, pinned in `.ruby-version` |
| Rails | **8.0.5.2**, resolved in `Gemfile.lock`; `Gemfile` specifies `~> 8.0.5` |
| Bundler | **2.6.5**, recorded in `Gemfile.lock` |
| Database | PostgreSQL; validated locally with 14.5, configured in `config/database.yml` |
| JSON | 2.x (`< 3`), because Rails 8.0 session serialization uses options removed in JSON 3 |

These are the versions implemented and tested, not a claim that the runtime is ready for production. See [Known limitations](#known-limitations).

## Installation and configuration

Run the commands below from the project root.

### Prerequisites

1. Install and activate the Ruby version in `.ruby-version` using your preferred Ruby version manager.
2. Install PostgreSQL and start its server.
3. Ensure your PostgreSQL role can create development and test databases. The parallel test suite also creates worker databases.
4. Have the native build tools required by your Ruby installation and gems. If `pg` needs to compile on your platform, PostgreSQL client headers / `libpq` must be available.
5. Install Google Chrome to run the browser tests. Selenium manages ChromeDriver and may need network access on its first run.

Install the Ruby dependencies:

```sh
gem install bundler -v 2.6.5
bundle install
```

Check the selected environment if needed:

```sh
ruby --version
bundle --version
bin/rails --version
bundle check
```

### Database connection

The default configuration uses a local PostgreSQL socket and the operating-system username as the database role:

| Environment | Database |
| --- | --- |
| Development | `portfolio_management_development` |
| Test | `portfolio_management_test` |

For a custom connection, configure `config/database.yml`, supply standard PostgreSQL connection environment variables, or use `DATABASE_URL`. For example, the following placeholders can be replaced with your local credentials:

```sh
export PGHOST=localhost
export PGPORT=5432
export PGUSER=your_postgres_role
export PGPASSWORD=your_postgres_password
```

`DATABASE_URL` overrides the configured connection. If you use it, provide a separate test database URL when running tests; do not reuse the development database. The app does not automatically load a `.env` file.

No market-data API key is required.

### Prepare the database and start Rails

```sh
bin/rails db:prepare
bin/rails db:seed
bin/dev
```

Open [http://localhost:3000](http://localhost:3000).

`db:prepare` creates and migrates the databases as necessary. Rails can load seeds when initializing a new development database; running `db:seed` explicitly afterward is safe and also creates the demo in an existing migrated database. Test database preparation is configured not to load demo records automatically.

`bin/dev` starts the Rails server directly. `bin/rails server` is an equivalent way to start it. Database preparation and seeds do not reset existing user edits.

## Domain model

```mermaid
erDiagram
    PORTFOLIO ||--o{ POSITION : holds
    STOCK ||--o{ POSITION : identifies
    PORTFOLIO ||--o{ ALLOCATION : targets
    STOCK ||--o{ ALLOCATION : identifies
```

Each position and allocation belongs to exactly one portfolio and one stock. Portfolios and stocks can exist without either relationship.

| Model | Responsibility |
| --- | --- |
| `Stock` | A shared financial instrument identified by a unique normalized symbol. Stores `last_price`; `current_price` returns that supplied quote without requesting an external price. |
| `Position` | Links a portfolio to a stock and stores its nonnegative share quantity. `market_value` multiplies quantity by `stock.current_price`. |
| `Allocation` | Links a portfolio to a stock and stores its target weight between 0 and 1. `0.40` means 40%. |
| `Portfolio` | Owns positions and allocations; calculates current value and weights; checks target totals; generates proposals; coordinates atomic dashboard edits. |

The separation between `Position` and `Allocation` is intentional: a stock can be a purchase target before any shares are owned. `Stock` is independent of `Portfolio`, allowing portfolios to hold the same instrument in different quantities.

Associations use `has_many`, `belongs_to`, and `has_many :through`:

- `portfolio.stocks`: instruments with position records, including zero-quantity records.
- `portfolio.allocated_stocks`: instruments with target allocation records.
- `stock.portfolios` and `stock.target_portfolios`: the corresponding inverse collections.

### Data integrity and decimal representation

| Field | Database type | Allowed values |
| --- | --- | --- |
| `Stock#last_price` | `decimal(24,12)` | Positive and below one trillion |
| `Position#quantity` | `decimal(24,12)` | Nonnegative and below one trillion |
| `Allocation#target_weight` | `decimal(13,12)` | Between 0 and 1, inclusive |

ActiveRecord represents these values with `BigDecimal`. Financial calculations do not use `Float`.

The database complements model validations with:

- Required columns and foreign keys preventing orphaned relationships.
- A unique stock-symbol index and a `CHECK` requiring a nonempty uppercase symbol without exterior whitespace, including tabs and newlines. Punctuation such as `BRK.B` is allowed.
- Unique `(portfolio_id, stock_id)` indexes on positions and allocations. These also protect against concurrent duplicate inserts, unlike ActiveRecord uniqueness validation alone.
- Numeric `CHECK` constraints for valid prices, quantities, and weights.
- An optional unique `Portfolio#seed_key` identifying the demo independently of its editable name.

Deleting a portfolio through ActiveRecord removes its positions and allocations, while retaining shared stocks. Referenced stocks cannot be deleted. Foreign keys also prevent direct SQL deletions that would leave orphaned rows.

An individual allocation does **not** require the other allocations to total 100% at every save. `Portfolio#fully_allocated?` checks that the persisted total is exactly 1, and `rebalance` requires that condition. This allows individual model records to be edited without imposing a cross-record validation on each row.

## Rebalance algorithm

`Portfolio#rebalance` returns an array of hashes:

```ruby
{
  stock_id: 123,
  symbol: "EXAMPLE",
  action: "BUY",                    # or "SELL"
  quantity: BigDecimal("1.5"),
  amount: BigDecimal("300")
}
```

The example illustrates the output format; the actual stock ID is assigned by the database. Quantities and amounts in returned operations are positive; `action` provides the direction.

### Steps

1. Read positions and allocations and index them by `stock_id`.
2. Require the complete target distribution to sum to exactly 1; do not normalize it automatically.
3. Obtain the union of held and targeted instruments.
4. Read all of their prices in one SQL query, copying each quote once for this execution.
5. Calculate each position's market value and the total portfolio value using those prices.
6. Calculate each instrument's target value and subtract its current value.
7. Emit `BUY` for a positive difference, `SELL` for a negative difference, and omit an exact zero.
8. Divide the absolute monetary difference by the same unit price to obtain the fractional share quantity.

A stock without a position has current quantity and value zero. A stock without an allocation has target weight zero, so any existing holding is proposed for complete sale. An explicit zero target has the same financial meaning.

### Formulas

For instrument `i`, let `q_i` be its current quantity, `p_i` its price for this execution, and `w_i` its target weight:

```text
current_value_i    = q_i × p_i
portfolio_value   = Σ current_value_i
current_weight_i  = current_value_i / portfolio_value   (if portfolio_value > 0)
target_value_i    = portfolio_value × w_i
difference_i      = target_value_i − current_value_i
proposed_quantity = |difference_i| / p_i
proposed_amount   = |difference_i|
```

Since target weights sum to 1, the monetary value of sales funds purchases without external capital. This is a proposal of how to redistribute the portfolio's existing invested value.

### Price consistency and read-only behavior

Each call reads a new batch of quotes with the ActiveRecord query cache disabled. It does not reuse earlier loaded association values or memoize prices indefinitely. All valuation, target differences, and quantities within that call use that same batch.

The optional block receives the valuation used for the proposal, while the return value remains the operations array:

```ruby
valuation = nil
operations = portfolio.rebalance { |snapshot| valuation = snapshot }
```

The dashboard uses this block so its cards, tables, charts, and operations do not accidentally use two different price batches.

`rebalance` does not change quantities, save records, create orders, or open a database transaction. Positions and allocations are read in separate queries, so it does not promise a transactionally consistent snapshot across simultaneous edits of all tables. The guaranteed price consistency comes from the single quote query.

### Complexity and queries

Let `n` be the number of positions, `m` the number of allocations, and `k` the number of distinct instruments in their union (`k <= n + m`).

| Aspect | Cost |
| --- | --- |
| In-memory rebalance processing | O(n + m), assuming average constant-time hash lookup |
| Additional memory, including results | O(n + m) |
| SQL reads for a valid distribution | Three: positions, allocations, and the batch of stocks |
| Optional valuation supplied to the block | O(k) additional processing and memory; no additional SQL |
| Alphabetical dashboard ordering | O(k log k), performed by the view, outside the financial algorithm |

These estimates describe the in-memory calculation, not database/network latency. The current-value helpers preload stocks with `includes(:stock)`; rebalance uses indexed collections and a batch quote read instead of per-position or per-allocation stock queries. Tests compare query counts with 4 and 40 instruments.

## Assumptions, edge cases, and precision

The exercise assumes fractional shares, one currency (USD in the dashboard), nonnegative holdings, strictly positive available prices, and no commissions, taxes, slippage, or external contributions. There are no short positions, cash-account allocation, live quotes, historical charts, order execution, or authentication.

| Scenario | Behavior |
| --- | --- |
| Already balanced | Returns `[]` |
| New target instrument | Proposes a purchase funded by sales |
| Held instrument absent from targets or assigned zero weight | Proposes a full sale |
| Valid targets but no positions, or only zero quantities | Returns `[]`; no capital is invented |
| Missing targets or a total below/above 100% | Raises `Portfolio::InvalidAllocationError`, even when capital is zero |
| Negative quantities or missing/nonpositive prices on write | Rejected by model validations and database constraints |
| A price unavailable while valuing the portfolio | Raises `Portfolio::InvalidPriceError`; the UI returns an error without retrying the failed valuation |
| Total value zero | `total_value` is decimal zero; `current_weights` is `nil`, explicitly meaning undefined weights |
| Zero-quantity position with a positive portfolio total | Its current weight is zero |
| Quote updated between calls | The next call uses the new quote |

Prices and quantities are stored to twelve decimal places. Dashboard target percentages accept up to ten decimal places, corresponding to twelve places in the stored weight. Excess percentage precision is rejected before ActiveRecord can round an invalid distribution into a valid one; trailing zeroes that do not change the value are accepted.

Intermediate market values and proposal amounts are not rounded to cents or forced to the storage scale. Repeating divisions such as `1.5 / 7` still require a finite decimal approximation. Consequently, `quantity × price` can differ minutely from `amount`. The deterministic invariant tests use absolute tolerances of `1e-24` for their small-value monetary and weight comparisons; this is a test criterion, not a minimum-trade threshold or a general execution policy. Genuine small differences are not silently discarded.

## Rails Console example

After preparing and seeding the database:

```sh
bin/rails console
```

Use the existing demo without changing its holdings:

```ruby
portfolio = Portfolio.demo.sole
portfolio.total_value.to_s("F")  # => "5903.5" on a fresh demo
portfolio.fully_allocated?        # => true

valuation = nil
operations = portfolio.rebalance { |snapshot| valuation = snapshot }
operations.size                  # => 5
valuation[:total_value].to_s("F") # => "5903.5"

portfolio.trade_totals(operations).transform_values { |value| value.to_s("F") }
# => { "BUY" => "1536.575", "SELL" => "1536.575" }

exit_trade = operations.find { |operation| operation[:symbol] == "GOOGL" }
exit_trade.transform_values { |value| value.is_a?(BigDecimal) ? value.to_s("F") : value }
# Includes symbol: "GOOGL", action: "SELL", quantity: "3.0", amount: "525.0".
# stock_id is assigned by the database.
```

These expected results apply to the initial demo data below. If you edit prices, quantities, or targets, subsequent results will reflect those edits; rerunning seeds intentionally does not restore the defaults.

## Demo data and dashboard

All seed prices are **fictional and deterministic**. Real-world ticker symbols are used only as recognizable identifiers; no current market information is requested.

| Symbol | Fictional unit price | Shares | Current market value | Target weight |
| --- | ---: | ---: | ---: | ---: |
| AAPL | $195.50 | 12 | $2,346.00 | 25% |
| MSFT | $425.00 | 4.5 | $1,912.50 | 30% |
| NVDA | $140.00 | 8 | $1,120.00 | 25% |
| GOOGL | $175.00 | 3 | $525.00 | 0%, no allocation record |
| AMZN | $225.00 | 0, no position record | $0.00 | 20% |

Initial total value: **$5,903.50**. The suggested monetary changes are:

| Symbol | Action | Amount, before display rounding |
| --- | --- | ---: |
| AAPL | SELL | $870.125 |
| MSFT | SELL | $141.45 |
| GOOGL | SELL | $525 |
| NVDA | BUY | $355.875 |
| AMZN | BUY | $1,180.70 |

Total buys and sells are **$1,536.575 each**, displayed as **$1,536.58**. GOOGL illustrates a full exit and AMZN illustrates a new purchase target.

### Seed idempotency

The demo has a unique `seed_key`, so renaming it does not create another demo. Existing demos from the earlier name-based seeds are adopted without resetting their contents.

Subsequent seed runs do not duplicate records, reset names/prices/quantities/targets, or recreate relationships deliberately removed by the user. A stock symbol already present when creating the demo retains its existing price, because quotes are shared across portfolios. Therefore, the initial numbers above apply to a fresh database.

### Interaction flow

1. Open [http://localhost:3000](http://localhost:3000). The homepage prioritizes the demo; otherwise, it opens the first portfolio or shows an empty state.
2. Compare current and target donut charts, total value, and the holdings table.
3. Edit share quantities, current prices, or target percentages. Charts and calculated values continue to represent saved inputs.
4. Click **Save changes**. Pending edits hide any previous proposal and disable calculation until saved.
5. Click **Calculate rebalance** to invoke `Portfolio#rebalance` on persisted data.
6. Review `BUY` and `SELL` operations and their totals. No operation is executed or persisted.

The dashboard edits instruments already present in positions or allocations; it does not include a stock-catalog management interface. Changing a stock's price affects every portfolio sharing that stock.

### Atomic editing and HTTP behavior

`Portfolio#update_holdings` validates the entire submitted set and requires its target weights to sum to 100% before saving. It locks the portfolio to serialize these edits and locks shared stocks in ID order. Prices, quantities, and targets are saved in one transaction, which rolls back if persistence fails.

This aggregate update is intentionally separate from `rebalance`. Individual `Allocation` records remain independently editable from the model, but the complete dashboard submission must be valid.

| Request | Responsibility |
| --- | --- |
| `GET /` | Open the demo or the available fallback |
| `GET /portfolios/:id` | Show the dashboard |
| `PATCH /portfolios/:id` | Save the complete edit atomically |
| `POST /portfolios/:id/rebalance` | Calculate and render a read-only proposal |

Controllers load models, validate the parameter structure with `params.expect`, and present model results. Malformed containers return HTTP 400. Invalid values or distributions return HTTP 422 with submitted inputs preserved, while saved values remain unchanged. Unavailable prices produce an explicit HTTP 422 error state rather than a false zero valuation. Missing portfolios return HTTP 404.

### Technical decisions

- Separate holdings from targets to support instruments not yet owned.
- Use a shared stock catalog because quantity belongs to a portfolio relationship, not to the instrument itself.
- Keep financial rules in models and rendering/interaction in Rails views, helpers, Turbo, and Stimulus.
- Keep the calculation in `Portfolio`, with private helpers for loading and valuation; a Service Object is unnecessary at this size.
- Combine model validations with database constraints for understandable errors and integrity under concurrent writes.
- Require an exact target total instead of silently normalizing user intent.
- Use one fresh price batch per calculation and share the resulting valuation with the UI.
- Use a transaction for aggregate editing, while keeping proposal generation read-only.
- Use SVG and existing Rails frontend tools instead of adding a JavaScript charting or application framework.

## Tests and verification

Prepare a separate test database, then run all tests, including the browser tests:

```sh
RAILS_ENV=test bin/rails db:prepare
bin/rails test:all
```

Final local verification on December 16, 2026: **90 tests, 652 assertions, no
failures or errors**, including the browser tests. RuboCop passed. The console
example and the seeded dashboard calculation were also checked against the
running development application; no suggested trades or pending UI edits were saved.

Run narrower groups when needed:

```sh
bin/rails test                       # Model, constraint, and request tests
bin/rails test test/models
bin/rails test test/integration
bin/rails test:system                # Chrome / Turbo / Stimulus flows
bin/rubocop --cache false
```

The test database does not automatically load demo seeds during preparation. Seed tests load them explicitly; parallel workers use separate test databases. System tests recognize accessible input labels and close the browser after each case for isolation and compatibility with the installed Capybara/Chrome combination.

The suite checks known results, balanced/empty/zero-capital cases, full exits, new purchases, decimal fractions, invalid inputs, aggregate updates, database constraints, deterministic repeated runs, and fresh prices. Invariant tests simulate suggested quantities in memory, compare resulting weights with targets, verify sales finance purchases, and confirm persisted positions do not change. Request tests also verify that dashboard values use the same price batch as their proposal. Seed tests cover repeat execution, renamed demos, preserved edits, and deleted relationships.

Optional browser screenshots are written under `tmp/screenshots`:

```sh
CAPTURE_DASHBOARD=1 bin/rails test:system
```

Static security analysis is available separately:

```sh
bin/brakeman --no-pager
```

The Brakeman wrapper checks for its latest release and needs network access. Current runtime/framework warnings are documented below; a passing functional test suite does not imply that this scan passes. No line/branch coverage percentage is configured or claimed.

## Known limitations

- **Runtime maintenance:** the last review reported unsupported Ruby 3.2 / Rails 8.0 branches and a Ruby security advisory. Runtime/framework upgrades were not included in the selected fixes. See the [Ruby advisory](https://www.ruby-lang.org/en/news/2026/11/18/multiple-vulnerabilities-in-regexp-and-string/) and [Rails maintenance policy](https://rubyonrails.org/maintenance). This is a local technical demonstration, not a production deployment baseline.
- **Concurrent edits:** one price batch is consistent, but separate position/allocation reads are not a cross-table transactional snapshot. Dashboard locks serialize aggregate saves through that code path; they do not turn all external model writes into a versioned trading workflow.
- **Display precision:** monetary figures are shown to two decimal places and quantities to twelve. Very small positive proposals can appear as zero after display rounding; full returned values remain available in the model and in table cell titles. Those titles are not a substitute for an accessible expanded-precision display.
- **Smallest screens:** browser tests cover a 390 px mobile viewport. The review identified page overflow at 320 px; that layout follow-up remains outstanding. Tables intentionally scroll horizontally within their container.
- **Financial scope:** the assumptions above exclude execution constraints, minimum trade sizes, cash balances, fees, taxes, currency conversion, and external funding. The proposal is not an order execution engine.

## Use of Codex

Codex was used as a development assistant throughout this exercise: discussing the domain and assumptions, implementing models/migrations and the algorithm, building the dashboard, adding tests, investigating failures, reviewing the code, and preparing documentation. The implementation and design were developed iteratively through the conversation rather than presented as unaided work.

The author remains responsible for understanding, reviewing, and explaining the submitted solution.

Tests and verification results are reported as observed; they do not imply complete coverage or resolve the known limitations listed above.

**Shared conversation URL:** _Pending — add the shared Codex conversation link here before submission._

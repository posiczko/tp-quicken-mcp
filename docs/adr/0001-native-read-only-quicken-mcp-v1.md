# 1. Native, read-only Quicken for Mac MCP server in Zig (v1)

- **Date:** 2026-12-07
- **Status:** Accepted (amended 2026-12-07: reuse, JSON results, install targets; currencies, scheduled transactions, built-in categories; category tree, totals, refunds; cash flow tool; more row fields; three more reference tools; row filters)

## Context

The goal is an MCP server that lets Claude answer questions about Quicken for Mac data.
[dweekly/quicken-mac-mcp](https://github.com/dweekly/quicken-mac-mcp) (MIT) already does this in
Node, using better-sqlite3 over Quicken's Core Data SQLite file. We want a **native, read-only
port**: one Zig binary with no Node runtime. v1 covers the **core 4 tools**.

Requirements:

- Read-only. The database is never written.
- SQLite: our own thin Zig 0.17 wrapper, *inspired by*
  [vrischmann/zig-sqlite](https://github.com/vrischmann/zig-sqlite) (no package dependency),
  against **Homebrew's sqlite** (`/opt/homebrew/opt/sqlite`, 3.54.x).
- v1 tools: `list_accounts`, `list_categories`, `query_transactions`, `spending_by_category`.

Facts about the environment:

- The user's `.quicken` files are *not* in the reference project's auto-detect locations.
  Template `.quicken` files sit next to them.
- With Quicken closed, `<bundle>/data` is a 24 KB SQLite stub (only `Z_METADATA`,
  `Z_MODELCACHE`, `Z_PRIMARYKEY`, `ZDOCUMENTPROPERTY`) and `catalog` is encrypted. **Quicken must
  be running** for real data. This has to be detected (via the `ZACCOUNT` table) and reported
  clearly.

## Decision

### Design decisions

1. **MCP protocol: hand-rolled JSON-RPC 2.0 over stdio** (newline-delimited) with `std.json`.
   No dependency. The surface is small: `initialize`, `notifications/initialized`, `ping`,
   `tools/list`, `tools/call`, and a JSON-RPC error for unknown methods. stdout carries protocol
   messages only, and logs go to stderr.
2. **SQLite link: static `libsqlite3.a` from Homebrew**, found through
   `/opt/homebrew/opt/sqlite/{include,lib}`. The path can be overridden with a build option
   `-Dsqlite-prefix=…`. A static link means the built binary doesn't need brew at runtime.
3. **DB path: explicit only.** Taken from `QUICKEN_DB_PATH` (or a `--db <path>` argument), which
   may point at the `.quicken` bundle or its `data` file. Auto-detect is left out (YAGNI).
4. **Lazy, self-healing connection.** The server starts without a valid DB. Each tool call checks
   the file's inode and reopens if Quicken swapped the file. The DB is opened with
   `SQLITE_OPEN_READONLY`. If `ZACCOUNT` is missing, the call returns the error "Quicken must be
   running".
5. **Tool errors**: DB or argument problems become MCP tool results with `isError: true` and a
   message that doesn't expose the full path. Only protocol problems become JSON-RPC errors.
6. **Output**: each tool returns a JSON array of row objects as text content. Dates are ISO
   `YYYY-MM-DD`, converted from the Core Data epoch (+978307200). Amounts are rounded to cents in
   the aggregate.
7. **Port the SQL** from the reference tools with attribution (MIT): the `Z_ENT` lookup for
   `CategoryTag` comes from `Z_PRIMARYKEY`, the date is `COALESCE(ZPOSTEDDATE, ZENTEREDDATE)`, the
   end date is inclusive, and spending excludes transfers and report-excluded rows. All values are
   bound parameters. The only SQL built dynamically is the `?` placeholder lists.
8. **Two additions from [sgoley/quicken-mcp-server](https://github.com/sgoley/quicken-mcp-server)**
   (a QIF→DuckDB Python server), adapted to Quicken's database:
   - `list_accounts` also returns `institution_balance` and `balance_as_of`, taken from
     `ZACCOUNT.ZONLINEBANKINGLEDGERBALANCEAMOUNT` / `…DATE`. Both are null for unconnected
     accounts, and the tool description labels the value as institution-reported. It is never
     derived from transaction sums (see dweekly's `references/balances.md`).
   - `query_transactions` takes a `text` filter that matches payee, transaction note, or split
     note (sgoley's `search_transactions`), alongside the existing `payee_search`.
   - Not adopted: `run_sql` (deferred, and if added later it should be guarded by
     `SQLITE_OPEN_READONLY` + `sqlite3_stmt_readonly`, not keyword blocking); `get_summaries`
     (by month this is `spending_over_time`, so v2); QIF import, SSE transport, and CSV resources.

### Layout (library logic in `tp_quicken_mcp`, `main.zig` stays thin)

| File | Responsibility |
|---|---|
| `src/sqlite.zig` | Thin wrapper: `Db.open(path, .read_only)`, `prepare`, `bind` (int/float/text/null), `step`, typed column getters, `finalize`. Errors map to a Zig error set and keep `sqlite3_errmsg`. |
| `src/quicken/db.zig` | Path resolution (bundle → `data`), inode-checked lazy connection, decrypted probe, `CategoryTag` entity lookup (cached per connection), Core Data ↔ ISO date conversion. |
| `src/quicken/tools/*.zig` | One file per tool: arg struct (parsed by `std.json`), JSON input schema, `run(db, args, writer)`. |
| `src/mcp/jsonrpc.zig` | Read one line, parse the request, write a response or error. |
| `src/mcp/server.zig` | Method dispatch, tool registry (name, description, schema, handler), and `isError` wrapping. |
| `src/root.zig` | Re-exports the modules above. |
| `src/main.zig` | Gets `std.process.Init`, builds the stdio reader and writer, reads `QUICKEN_DB_PATH` / `--db`, runs the server loop. |
| `build.zig` | Links sqlite into the `tp_quicken_mcp` module (include path, static lib, `link_libc`) and adds the `sqlite-prefix` option. |

### Testing (TDD)

- **Synthetic fixture**: tests create an in-memory (or temp-file) SQLite DB with the minimal
  Quicken shape: `Z_PRIMARYKEY`, `ZACCOUNT`, `ZTAG`, `ZUSERPAYEE`, `ZTRANSACTION`,
  `ZCASHFLOWTRANSACTIONENTRY`. It includes splits, transfers, report-excluded rows, an
  uncategorized row, a null posted date, and an end-date boundary. It is modeled on the reference
  fixture, and **no real financial data** goes into the repo.
- Unit tests: the date conversions, the sqlite wrapper round trip, each tool against the fixture,
  the JSON-RPC parse and dispatch (unknown method, malformed JSON, notification with no response),
  and the "stub DB → Quicken must be running" path.
- All tests run under `std.testing.allocator` for leak detection.

### Implementation steps

1. build.zig: sqlite linkage, plus a smoke test that calls `sqlite3_libversion`.
2. `sqlite.zig` wrapper, test-first.
3. `quicken/db.zig`: dates, path resolution, probe, entity lookup.
4. The 4 tools against the fixture.
5. MCP JSON-RPC layer and server dispatch.
6. `main.zig` wiring. Replace the scaffold code, then update CLAUDE.md and add a README.

### Verification

- `zig build test --summary all` passes, and `zig fmt --check .` is clean.
- Protocol smoke test without Quicken: pipe `initialize` + `tools/list` JSON lines into
  `zig-out/bin/tp_quicken_mcp` and check that 4 tools are listed. A `tools/call` against the
  closed stub file should return `isError` with the "Quicken must be running" message.
- Live check (with Quicken open):
  `claude mcp add quicken-zig -e QUICKEN_DB_PATH="/path/to/YourFile.quicken" -- <abs path>/zig-out/bin/tp_quicken_mcp`,
  then ask Claude for accounts and last month's spending. For the same queries, compare against
  `npx quicken-mac-mcp` or `sqlite3 -readonly`.

## Consequences

- **Quicken must be running** whenever the server answers a tool call. When it's closed, the
  server returns a clear error instead of data.
- **macOS + Homebrew sqlite at build time.** Building needs `brew install sqlite` (or
  `-Dsqlite-prefix`). The static link means the resulting binary needs neither Homebrew nor
  Node at runtime.
- **No write support.** Categorizing or editing transactions is out of scope. Writing to Core
  Data's SQLite behind Quicken's back risks corruption (see the reference project's
  `docs/schema.md`).
- **We maintain the MCP layer ourselves.** We have no SDK to track, but protocol-version changes
  (for example new `initialize` fields) are our responsibility.
- **Schema drift.** Quicken's Core Data model changes between releases. Looking up `Z_ENT` at
  runtime covers entity numbering, but column renames would need code changes.
  dweekly's `docs/schema.md` is the reference to check against.

## Alternatives considered

- **Use dweekly/quicken-mac-mcp as-is.** It works, but needs Node 22+ and native
  better-sqlite3, and its tools aren't shaped to our questions. Rejected in favor of a
  dependency-free native binary.
- **A Zig MCP SDK.** No mature 0.17-compatible SDK exists, and it would be a dependency. The
  stdio JSON-RPC surface we need is small enough to write ourselves.
- **Vendored SQLite amalgamation** (via `build.zig.zon`). This pins the SQLite version and
  removes the Homebrew build requirement, but adds a package dependency. Rejected for now; it can
  be revisited if cross-machine builds matter.
- **vrischmann/zig-sqlite package.** Nicer to use, but it likely lags Zig 0.17 and is a
  dependency. We take its API ideas only.
- **QIF export + DuckDB (sgoley/quicken-mcp-server).** Works while Quicken is closed, but the
  data is only as fresh as the last manual export, and it needs a QIF parser plus DuckDB.
  Rejected for v1.

## Amendment (2026-12-07): reuse from sibling projects and query shape

Made while writing the implementation plan, after reading tp-things3-mcp and
tp-imap-mcp (same author, same toolchain):

- **Copied, not shared.** `src/sqlite.zig`, the MCP layer (`src/mcp.zig`),
  the stdin loop in `src/main.zig`, the forgiving argument parser (`Args`),
  `Date.parse`, the audit log (ADR 0002) and the install targets with
  `tools/mcp_config.zig` come from tp-things3-mcp, which got several of them
  from tp-imap-mcp. Each file names its origin. A shared Zig package would be
  a dependency, and is a separate decision if the copies drift.
- **Flat layout.** `src/*.zig` plus `src/tools/<tool>.zig`, not `src/mcp/` and
  `src/quicken/` folders.
- **Results built by SQLite.** Each tool is one static query ending in
  `json_group_array(json_object(...) ORDER BY ...)`. List filters are bound
  as JSON arrays and read with `json_each(?)`. No SQL is assembled at runtime,
  dates are formatted by `date(ts + 978307200, 'unixepoch')`, and amounts are
  `ROUND(x, 2)`. This needs SQLite ≥ 3.44, which a test enforces.
- **No entity cache.** `CategoryTag`'s `Z_ENT` is a subquery on `Z_PRIMARYKEY`
  in each query.
- **Literal text search.** `instr(lower(col), lower(?))` rather than `LIKE`,
  so `%` and `_` in user text are literal. Case folding is ASCII-only.
- **Forgiving arguments.** Numbers may arrive as strings, lists as JSON text
  or comma-separated strings, and empty strings count as absent (tp-things3-mcp
  behavior, learned from real clients).
- **Install targets.** `zig build install-claude-code` (and `-desktop`,
  `-chatgpt`, `install-local`) as in tp-things3-mcp. The registered entry
  comes from `config/mcp.json`, which holds the user's `QUICKEN_DB_PATH` and is
  git-ignored. `config/mcp.example.json` is committed.
- **Audit log** of every tool call: see ADR 0002.

## Amendment (2026-12-07): currencies, scheduled transactions and built-in categories

Made after the whole-project review and the first run against a real file,
which showed that the spending totals ported from the reference server can be
wrong:

- **Scheduled transactions are not transactions.** `ZTRANSACTION` holds
  `CashFlowTransaction`, `InvestmentTransaction` and `SmartCashFlowTransaction`
  rows, and the last are scheduled reminders that have not happened yet.
  Their splits carry amounts and dates, so a future rent reminder would show
  up in `query_transactions` and be counted by `spending_by_category`. Both
  tools now skip rows whose `Z_ENT` is `SmartCashFlowTransaction`'s, looked up
  in `Z_PRIMARYKEY` like `CategoryTag`. The test is `IS NOT`, so a model
  without that entity excludes nothing. The reference server has the same gap.
- **Currencies are never summed together.** `ZACCOUNT.ZCURRENCY` is now
  returned by `list_accounts` and on every `query_transactions` row, and
  `spending_by_category` groups by category *and* currency, returning one row
  per pair with a `currency` field. A category with spending in two currencies
  appears twice. This follows dweekly's own `references/cash-flow.md`, whose
  spending query keeps currencies separate, though its tool does not.
- **Not converted.** No exchange rates are applied: Quicken's rates are not
  read, and a converted total would hide which rate was used. A client that
  wants one figure can convert the rows itself.
- **Card payments and adjustments are not spending.** On the real file, card
  bills paid from checking sit in Quicken's built-in category Transfer →
  Credit Card Payment as ordinary negative splits, not as linked transfers,
  so the transfer columns miss them, and the purchases they pay for are
  already counted on the card. `spending_by_category` now leaves out splits
  whose category or parent is a built-in (`ZTYPE` 0) category with internal
  name `Transfer` or `Adjustment`. The built-in Uncategorized category is
  kept, because it holds real purchases. `query_transactions` still returns
  every row.
- **Business categories have their own types.** Quicken's `ZTAG.ZTYPE` is 1
  expense, 2 income, 3 business expense, 4 business income and 0 for its
  built-in groups. `list_categories` reports `business_expense` and
  `business_income` instead of `other`, and its `expense` and `income` filters
  include the business categories of that kind.
- **Day boundaries stay in UTC.** The real file stores every posted and
  entered date at 12:00 UTC, so the UTC date is the calendar date for users
  from UTC−12 to UTC+11. No change.

Consequences: `spending_by_category` rows gain a field and can repeat a
category, so a client that keyed rows by category alone must add currency.
A card payment filed under a user category, or left uncategorized, still
counts: the server cannot tell it from a purchase. The tests' fixture has a
scheduled reminder, a euro credit card, a card payment, an adjustment and
business categories so these rules stay pinned.

## Amendment (2026-12-07): category tree, totals that survive the limit, refunds

Made after a second review that probed a real file for what the code assumed.
Its categories nest more than two levels deep, and its database uses a rollback
journal rather than WAL.

- **Categories are a tree, not parent and child.** The ported SQL looked one
  level up (`ZPARENTCATEGORY`). On a deep tree that gives rows at mixed
  levels: spending filed directly on a mid-level category was counted in its
  parent's row and missing from its own, so no row held that category's real
  total. A shared recursive CTE (`tools.category_tree`) now gives every
  category its depth and its path from the top.
  - `spending_by_category` replaces `group_by` with `level` (default 1, the
    top-level categories). A split is grouped under its ancestor at that
    depth, or under its own category when that is shallower. Rows therefore
    never overlap, and every level sums to the same total. A new `category`
    argument narrows to one branch, which is how a client drills down.
  - `query_transactions` and `list_categories` return the path, and the
    `category` filter matches the path, so it covers the whole branch.
  - Rejected: keeping `group_by: parent_category`. Its totals cannot be made
    consistent on a tree deeper than two levels.
- **`query_transactions` returns an object, not an array.** It holds
  `transactions` (at most `limit` rows), `total_rows`, `truncated`, and
  `totals`: the sum, row count and transaction count of every match, per
  currency. With a bare array, a client that asked for one payee's spending
  got the first 100 rows and no sign that more existed, and summed
  them. The object costs one changed result shape; the audit log still
  records the number of rows returned.
- **Unknown arguments are errors.** A misspelled filter (`payee` for
  `payee_search`) used to be ignored, returning everything as if filtered.
  Arguments are now checked against the tool's own `input_schema` before the
  handler runs, and the error lists the valid names.
- **Refunds are netted.** Spending counts negative splits, plus positive
  splits on expense and business expense categories (`ZTYPE` 1 and 3), as
  Quicken's reports do. Each row also reports its `refunds`. Money in on an
  income category or with no category is not a refund and is not counted.
- **A save in progress is not "locked".** With a rollback journal a read can
  meet Quicken's write lock. SQLite's busy result is now told apart from the
  locked stub and reported as "Quicken is saving its data right now", instead
  of telling the user to open a file that is already open.

Consequences: three result shapes changed in one day (`group_by` removed,
`query_transactions` wrapped in an object, new fields on category rows), so
the version moves to 0.2.0. Clients that named `group_by` now get an
unknown-argument error that lists `level`. The tree query runs on every
category-aware call; on a real file with years of history the slowest call
measured took under 100 ms.

## Amendment (2026-12-07): a cash flow tool

The four v1 tools could not answer any question about income, and a month-by-month
view of spending took one `spending_by_category` call per month.

- **`cash_flow` is a fifth tool.** It returns one row per period (`month` by
  default, or `year`) and currency, with `income`, `spending`, `net` and
  `transaction_count`.
- **One definition of what counts.** The conditions that leave out transfers,
  the built-in Transfer and Adjustment categories, scheduled transactions and
  report-excluded transactions moved from `spending_by_category` into
  `tools.counted_money`, and the spending test into `tools.is_spending`. Both
  tools use them, and a test holds their spending totals equal. Two tools that
  disagreed about a month's spending would be worse than having one tool.
- **Income is the remainder.** Every counted split is either spending (money
  out, or a refund on an expense category) or income, with the one exception
  below.
- **Uncategorized money in is flagged, and dropped on credit cards.** It can be
  a large part of a year's income. In checking it
  may be income or an unmarked transfer, and the data cannot say which, so it
  stays in `income` and is also reported as `uncategorized_income`. On a
  credit card account it is a payment or a credit, never income, so
  `cash_flow` leaves it out of `income` and `net`. "No category" means none at
  all or Quicken's built-in Uncategorized (`tools.is_uncategorized`). The
  spending side keeps its known gap: an uncategorized payment out of checking
  still counts as spending.
- **Spending stays negative,** as in `spending_by_category`, so `net` is
  `income + spending`.
- **Same default accounts as spending** (checking and credit card), so the
  figures line up. The cost: income paid into other accounts, such as savings
  interest, is missed until the caller names those accounts. The tool
  description says so.
- **Periods with no activity have no row.** Filling gaps would need a calendar
  per currency for little gain; a client can see the gap.
- Rejected: an `income_by_category` tool. Income categories are few, and
  `query_transactions` with a `category` filter and its `totals` already
  answers "how much from this source".

Consequences: the version moves to 0.3.0. A negative amount on an income
category (a paycheck deduction entered as its own split, say) counts as
spending in both tools, as before.

## Amendment (2026-12-07): check number, reconcile status and transfer flag on rows

`query_transactions` rows gain three fields. They are additions, so no client
breaks.

- **`is_transfer`** uses the same test that keeps transfers out of spending: a
  send or target account on the transaction, or a non-empty `ZTRANSFER` on the
  split. A client can now see why a row in the list is missing from a spending
  total.
- **`check_number`** is `ZTRANSACTION.ZCHECKNUMBER` as text. Quicken stores
  "none" as NULL or as an empty string; both become null.
- **`reconcile_status`** maps `ZTRANSACTION.ZRECONCILESTATUS`: 2 is
  `reconciled`, 1 is `cleared`, and 0 or NULL is `uncleared`. Quicken does not
  document these values. They were read off a real file: every transaction
  linked to a reconciliation record has status 2, none from the last 30 days
  does, and nearly all rows downloaded from a bank that are not yet reconciled
  have status 1. If a future Quicken version adds a value, it reads as
  `uncleared`.
- Not added: filters on these fields, and the name of a transfer's other
  account. Neither was asked for.

## Amendment (2026-12-07): spending_over_time, search_payees and list_portfolio

Three more of the reference server's tools are ported, each changed where the
earlier amendments require it. The version moves to 0.4.0. `raw_query` remains
out (see Design decision 8).

- **`spending_over_time` sums `spending_by_category`'s own rows.** That tool's
  CTEs are exported as `spend_cte` and reused whole, so the two cannot count
  differently; a test holds their totals equal. The reference counts only
  negative splits and groups by parent category.
  - `level` replaces the reference's `group_by_category` flag: omitted gives
    one row per period, and a number breaks each period down at that depth of
    the tree.
  - `period` is `month` or `year`, and `category` narrows to a branch, as in
    the sibling tools.
  - It overlaps `cash_flow`, which also gives spending per period. It is kept
    because only it can break a period down by category.
- **`search_payees` returns an object** with `total_rows` and `truncated`,
  following the rule for any tool with a row limit. It adds
  `last_transaction_date`, skips scheduled transactions, and breaks ties by
  name so the order is stable. The audit log counts its `payees` array.
- **`list_portfolio` uses the query from the reference's own
  `references/investments.md`,** not the one in its tool: holdings are grouped
  by account and security keys, and the latest quote is chosen per security
  key instead of per ticker.
  - `currency` is the account's (`ZACCOUNT.ZCURRENCY`). `ZSECURITY.ZCURRENCY`
    is missing from older Quicken files, and on the real file the two agree
    for every position.
  - `gain_loss` is null without a positive cost basis, like the reference's
    percentage; the reference still reported an amount.
  - The percentage multiplies by `100.0` before dividing. Quicken's DECIMAL
    columns can hold integers, and integer division returned 0.
  - No live quotes are fetched. The server makes no network requests.

## Amendment (2026-12-08): filters on the newer row fields

`query_transactions` can now filter on the three fields added to its rows. The
version moves to 0.5.0.

- **`reconcile_status` is a list,** so "not yet reconciled" is
  `["cleared","uncleared"]` without a separate negation argument. Values are
  checked against the three names, ignoring case; an unknown one is an
  argument error and not an empty result.
- **`check_number` is an exact match,** unlike the other text filters, because
  part of a check number is a different check. A number is accepted as well
  as text, since clients send `1042` unquoted.
- **`is_transfer` is a boolean** that keeps only transfers or leaves them out.
  It is decided per split, as the row flag is.
- The filter and the row field are built from the same SQL fragment, so they
  cannot disagree. Totals follow the filters, like every other filter.
- The reconcile mapping is still inferred (see the row-fields amendment), so
  the filter carries the same caveat.

## Amendment (2026-12-08): list_renaming_rules and list_quickfill_rules

Two tools read Quicken's payee rules. Neither is in the reference server; the
tables and columns were read from a real file. The version moves to 0.6.0.

- **Two tools, not one.** A file can have a handful of renaming rules and
  hundreds of QuickFill rules. The first fits a plain array. The second needs a filter and a row
  limit, so it returns an object with `total_rows`, `truncated` and `rules`,
  and the audit log counts its `rules` array.
- **`list_quickfill_rules` has an `offset`,** the first tool that does. Its
  limit stops at 500 and a file can hold more rules than that, so without one
  the full list could not be read. `truncated` means "more rules follow this
  page", which is the same as before when the offset is 0.
- **`rule_type` is named, and the naming is inferred.** `ZRULETYPE` holds 1
  and 2 on the real file. Every rule of type 1 has a Quicken name and an
  empty statement name, and their pattern equals the Quicken name; every rule
  of type 2 has a statement name and an empty Quicken name. So 1 is reported
  as `quicken_name` and 2 as `statement_name`. A few rules are thin evidence,
  and Quicken documents neither value. Any other number is passed through as
  text, so a wrong or missing name shows up and is not hidden.
- **The name a rule does not use is null.** Quicken stores it as `''`; the
  server reports null, as the other tools do for a value that is absent.
- **An amount of 0 is reported as null.** Nearly every rule stores 0 and very
  few hold an amount, so 0 means the rule sets none. The
  same holds for splits.
- **Splits are read from the rule down.** Some split rows on the real file
  belong to no rule; starting from `ZQUICKFILLRULE` leaves them out. Splits
  are ordered by `ZSEQUENCENUMBER`.
- **A split's category is its full path,** from `tools.category_tree`, as in
  the other tools. A transfer split has no category and names its account
  through `ZTRANSFERACCOUNT`.
- **One row per rule, not per payee.** Several rules can share a payee name.
- **Deleted QuickFill rules are left out.** Deleting a rule in Quicken keeps
  its row, sets `ZDELETIONCOUNT` to 1 and detaches its splits. After some
  deletions the real file held more rows than Quicken's window showed, and the
  rows with a count of 1 were exactly the extra ones, all with no splits. The tool
  keeps rows whose count is 0 or NULL. `ZRENAMINGRULE` has the same column,
  but no renaming rule had been deleted, so that tool is unchanged.
- **`search_payees` leaves out merged and deleted payees,** by the same
  column on `ZUSERPAYEE`. After a round of merges the real file held
  payees with a raised count (1 or 2), none with a transaction, and all were
  listed with a count of 0. A payee with a raised count that still had
  transactions would be kept, so no transaction's payee can vanish from the
  search; the real file has no such payee.
- **Rules are not counted money.** Nothing is summed, so `counted_money` and
  the currency rule do not apply.

## Amendment (2026-12-16): list_budgets and budget_vs_actual

Two tools read Quicken's budgets. The reference server has neither; the tables
were read from a real file with several yearly budgets. The version moves to 0.8.0.

- **How a budget is stored.** `ZBUDGET` has line items (`ZBUDGETLINEITEM`, one
  per category), and each has one target (`ZBUDGETTARGET`) per month, with the
  month in `ZEFFECTIVEDATENUM` as `YYYYMM`. Expense targets are positive and
  income targets negative. Deleted targets keep their row with a raised
  `ZDELETIONCOUNT` and no line item.
- **A parent's target covers its branch; this is inferred.** On the real file
  a parent with a target equals or exceeds the sum of its subcategories in
  most months, and is usually nearer to the branch's actual spending than to
  the parent's own. Adding all targets up would count them twice.
- **Where the subcategories add up to more, their sum counts.** Those months
  are in a few categories, and in most of them a subcategory was edited after
  the parent. So a branch is worth the larger of the two. Quicken's own budget
  window was not compared.
- **The fold.** That rule needs the deepest categories first, and SQLite
  allows no grouping in a recursive query. `fold` visits one category at a time
  and keeps the sums in a JSON object, so the tool is still one static query.
- **Rows never overlap.** At deeper levels a parent's row holds only what its
  subcategories do not account for, as in `spending_by_category`.
- **Actual spending is `spend_cte`, unchanged,** so it equals
  `spending_by_category`. An independent calculation matched targets and
  actuals on the real file in 48 comparisons.
- **Spending is positive here.** Targets are stored that way, and "target minus
  actual" is easier to read without signs. The description says so.
- **Months, not dates.** Targets are monthly, so part of a month cannot be
  compared fairly.
- **No budget is null, not zero.** A model told "target 0" would report
  everything as over budget.
- **Left out:** income targets, rollover (`ZROLLOVERMODE` is 0 throughout the
  real file) and the accounts picked for a budget. Their join table is named
  after entity numbers that can change, and it is empty on the real file.

## Amendment (2026-12-16): budgets checked against Quicken's budget window

The maintainer compared 0.8.0 with Quicken's own budget window, and it was
wrong. The rules below replace the matching points of the amendment above. They
reproduce all 48 figures on the screen compared: targets and actuals for the
expense total and three top-level categories, for January to May and the whole
of 2023. The version moves to 0.8.1.

- **A parent's own target stands.** It counts even when it is 0 or less than
  the sum beneath it. The sum counts only when the parent has no target for the
  month. "The larger of the two" matched none of the totals compared.
- **Accounts are those used in reports** (`ZACCOUNT.ZUSEDINREPORTS`), whatever
  their type. Counting accounts left out of reports caused most of the error.
- **Only budgeted categories count:** those with a line item, or beneath one.
  The line counts even without a target. What is left out is returned as
  `not_in_budget`, so that spending is not lost from sight.
- **Money out on an income category** lowers income in Quicken, so it is not
  spending (see the next amendment).
- **Still inferred:** spending with no category at all is treated as Quicken's
  Uncategorized. The months compared had none.
- **The lesson.** The 48 comparisons made for 0.8.0 were against a second
  calculation that shared the same wrong assumptions. A rule about what Quicken
  shows has to be checked against Quicken.

## Amendment (2026-12-16): default accounts follow Quicken's reports

Every summing tool counted checking and credit card accounts by default. The
maintainer's Category Summary report for one month showed that to be wrong:
accounts left out of reports were counted, which overstated the spending.

- **The default is now every account with `ZUSEDINREPORTS` set,** of any type.
  With it, all 52 category lines of the report match to the cent, and so do
  `cash_flow`'s income, spending and net. This replaces "same default accounts
  as spending (checking and credit card)" above.
- **The accounts left out are Quicken's "separate accounts".** Its Edit Report
  window offers "All accounts (except separate accounts)", and the accounts
  ticked there are exactly the ones with the column set.
  Hidden and closed accounts do count.
- **Asking still wins.** `account_types` and `account_names` include a separate
  account.
- **One rule for all,** in `tools.countedAccounts`.
- **The category decides between spending and income.** Money back on an expense
  category was already a refund. Money out on an income category now lowers
  income in the same way (`tools.is_spending`); it used to be spending. With
  that, the report for the whole of 2023 matches to the cent: income, spending
  and net for each month, and 84 category figures.

## Amendment (2026-12-16): share movements are not spending

Counting every account brought in investment accounts, where Quicken files each
trade under a built-in category such as Buy, Sell or Short Sell. 0.8.1 counted
those as spending and income. The year used to check it had no trades; a
comparison with another year's budget showed it. The fix is in 0.9.0.

- **Category type 0 is neither income nor expense.** It holds Transfer,
  Adjustment, the share movements under Investments, and Uncategorized. Only
  Uncategorized counts (`tools.counted_money`).
- **Dividends and interest are income** (type 2) and still count.
- **Gains and losses on sales are not reported.** Quicken works them out from
  lots and its report counts them as income. In the year compared, they were the
  whole difference between the report's income and `cash_flow`'s, month by month.
- **Checked:** the 2021 budget's targets and spending for all 12 months and the
  year, and the 2023 budget one level down, agree to the dollar.

## Amendment (2026-12-16): options in list_portfolio

The maintainer compared `list_portfolio` with Quicken's portfolio view. Funds
agreed; options did not.

- **An option's units are contracts.** `ZSECURITY.ZSHARESPERCONTRACT` holds the
  shares in one, and 0 for anything that is not an option. `shares` is now
  units times that, as Quicken shows it, so `market_value` and the gain follow.
- **A short position has a gain.** Its cost basis is negative (what the sale
  brought in), so a gain is null only when the cost basis is 0, and the
  percentage divides by the basis without its sign. This replaces "null without
  a positive cost basis" above. For a holding with no cost recorded Quicken
  shows its whole value as gain; the tool keeps null.
- **Not compared:** bonds.

## Amendment (2026-12-16): list_accounts works out balances

Until now balances came only from the bank, and v1 ruled out deriving them from
transactions. The maintainer compared them with Quicken's sidebar: the bank's
figure can be months old, and for an investment account it is only the cash.

- **`balance` is the sum of the account's transactions,** without scheduled
  ones, plus its holdings at the latest stored price, each rounded to the cent.
  This replaces "never derived from transaction sums" in v1. It gives the
  sidebar's figure for every account compared, of every type, and its total.
- **Report-excluded transactions count.** They move money all the same.
- **The bank's figure stays** in `institution_balance`, with its date.
- **Null, not too low.** A holding with no price makes the balance null.
- **One holdings query,** `list_portfolio.priced_cte`, serves both tools.
- **Transactions dated after today are left out.** Checked by adding one in
  Quicken: the sidebar did not change.

The version moves to 0.9.0.

## Amendment (2026-12-16): accounts that track only holdings

An investment account in Quicken can track transactions or only holdings
(`ZACCOUNT.ZSIMPLEINVESTING` is 1). The second kind still stores transactions
from the bank, and `ZUSEDINREPORTS` is set, but Quicken's category report
leaves the account out. Years compared earlier had nothing in such an account
that counted, so they matched without this rule.

- **The default accounts leave them out** (`tools.countedAccounts`). Asking by
  name or type still includes them. `list_accounts` and `list_portfolio` are
  unchanged.
- **Checked:** a further year's report, by month: every spending category
  matches to the cent, and so does income, with two known differences. Gains on
  selling shares are not in `cash_flow`, and money in with no category on a
  credit card is income in Quicken's report but left out here, as decided above.

The version moves to 0.9.1.

## Amendment (2026-12-16): gains on sales in cash_flow

Gains on sales were the whole difference between `cash_flow`'s income and the
report's in one year. They can be read from the file after all.

- **`ZLOTMOD` holds what each trade did to each lot:** units and cost before and
  after. A gain is the trade's money less the cost that left the lot, so the
  cost basis method (FIFO or other) is already applied. A trade over several
  lots splits its money by units. Short positions need no special case.
- **Only trades count** (Sell, Buy to Cover and the like). Add Shares and Remove
  Shares also close lots, when an option expires or is exercised, but Quicken's
  report shows no gain for them.
- **`realized_gain` is a part of `income`,** as `uncategorized_income` is, so the
  totals agree with Quicken's and a client can still take it out.
- **No recorded cost means the whole sale is gain,** as in Quicken. This differs
  from `list_portfolio`, which gives no gain then: here the totals must agree.
- **Checked:** income and net match the report for every month of two years, one
  with trades in 11 months and one with none. In a third year only credit card
  credits with no category differ.

This replaces "gains and losses on sales are not reported" above. The version
moves to 0.10.0.

## Amendment (2026-12-16): separate accounts in list_accounts

Adding up every `balance` gave more than the total in Quicken's sidebar, which
leaves out separate accounts.

- **`separate` says which they are** (`ZUSEDINREPORTS` is 0). They stay in the
  list: the sidebar shows them too, under their own heading.
- **The description tells the model** to leave them out of totals and to say so.
  The server returns no total of its own: one figure would hide currencies and
  accounts with no known balance.
- **Holdings-only accounts are not separate.** Quicken's total includes them,
  though its reports do not.

The version moves to 0.11.0.

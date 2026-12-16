# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`tp-quicken-mcp` is a read-only MCP server for Quicken for Mac. It is a single Zig binary
(`tp_quicken_mcp`) that speaks JSON-RPC 2.0 over stdio, with twelve tools: `list_accounts`,
`list_categories`, `query_transactions`, `search_payees`, `spending_by_category`,
`spending_over_time`, `cash_flow`, `list_portfolio`, `list_renaming_rules`,
`list_quickfill_rules`, `list_budgets` and `budget_vs_actual`. It has no package dependencies. SQLite is linked statically from Homebrew through hand-written `extern`
declarations in `src/sqlite.zig`, with no headers and no translate-c. `README.md` is the
user-facing reference, and `docs/adr/` records the design decisions (ADR 0001's amendments
hold the rules for what counts as spending, each checked against a real file). Much of the plumbing is
copied from the sibling projects `../tp-things3-mcp` and `../tp-imap-mcp`, and each file
names its origin.

## Toolchain

Zig **0.17.1** (`minimum_zig_version` in `build.zig.zon`). APIs differ sharply from older
Zig: `main` takes `std.process.Init`, I/O goes through an explicit `std.Io` instance, and
`std.ArrayList` is unmanaged (allocator passed per call). Load the `zig-0.17` skill before
writing or reviewing Zig here; reach for the other `zig-*` skills by topic (build system,
JSON, testing, HTTP). Requires `brew install sqlite` (≥ 3.44, which a test enforces).

## Commands

- Build: `zig build -Doptimize=safe` (output in `zig-out/bin/tp_quicken_mcp`)
- All tests: `zig build test --summary all` (library, executable and `tools/mcp_config.zig`)
- One test, or a group, by name substring (library module only):
  `zig test src/root.zig -lc /opt/homebrew/opt/sqlite/lib/libsqlite3.a --test-filter "<name>"`
- Format: `zig fmt src tools build.zig` (CI-style check: `zig fmt --check src tools build.zig`)
- Install: `zig build install-local`, `install-claude-code`, `install-claude-desktop` and
  `install-chatgpt` (plus `uninstall-*`). The client entry comes from `config/mcp.json`,
  which is git-ignored and copied from `config/mcp.example.json`.
- Full rebuild: `zig build clean`

To drive the server by hand, pipe JSON lines into it (see README "Verify by hand"). All
tools are reads, so they are safe to run against the user's real file. Set
`TP_QUICKEN_MCP_AUDIT=0` for ad-hoc runs to keep them out of the user's audit log.

## Architecture

Request flow: `main.zig` reads one line from stdin. `mcp.handleMessage` handles the
JSON-RPC. For `tools/call` it runs `tools.call`, which parses the arguments (`tools.Args`),
gets the database from `quicken_db.Connection.get()` and runs that tool's single static
SQL query. SQLite builds the result with `json_group_array(json_object(...))`, and list
filters are bound as JSON arrays read with `json_each(?)`. `mcp.zig` appends every
`tools/call` to the audit log (`audit.zig`, ADR 0002); logging never fails a call.

Invariants:

- The Quicken database is opened **only** read-only (`sqlite.Db.open(path, .read_only)`).
  `.read_write_create` exists for test fixtures.
- stdout carries protocol messages only. Diagnostics go to stderr via `std.log`.
- Messages returned to clients never include the Quicken file's path.
- Quicken swaps `<bundle>/data` for an encrypted stub when it closes the file, so
  `Connection.get()` checks the inode on every call and reports `QuickenNotRunning` when
  `ZACCOUNT` is missing.
- Tests use the synthetic fixture in `src/fixture.zig`; never commit real financial data.
  Expected failures are logged at `warn`, and tests that trigger them set
  `std.testing.log_level = .err`.
- New tools go in `src/tools/<name>.zig` and are registered in `tools.all`.
- Arguments a tool's `input_schema` does not name are rejected before its handler runs
  (`Args.rejectUnknown`), so a new argument must be added to the schema too.
- Quicken categories nest several levels deep. Queries that roll up or filter by category
  start from `tools.category_tree` (a recursive CTE giving each category's `depth` and
  `path`); never look only one level up through `ZPARENTCATEGORY`.
- `query_transactions` returns an object with `total_rows`, `truncated` and per-currency
  `totals` over every match, because a client that sums a truncated list gets a wrong
  answer. Keep any new list tool with a row limit to the same shape (`search_payees` has
  `total_rows`, `truncated` and `payees`; `list_quickfill_rules` has `rules`), and teach
  `audit.loggedResult` its array's name.
- Sums never mix currencies: group by `ZACCOUNT.ZCURRENCY`.
- What counts as real money in or out is defined once, in `tools.counted_money` and
  `tools.is_spending`. Every tool that sums uses them (`spending_over_time` reuses
  `spending_by_category.spend_cte` whole), and tests hold the three tools' spending equal. Change the rule there, not in one tool.
- Budgets follow Quicken's budget window, checked figure by figure (ADR 0001). A parent's own
  target covers its whole branch, even at 0 or below its subcategories' sum, which counts only
  when the parent has none. `budget_vs_actual` reports spending as positive, unlike the other
  tools. Its actual side is `spend_cte`, only for categories with a budget line on them or
  above; the rest is `not_in_budget`.
- Sums default to the accounts with `ZUSEDINREPORTS` set, of any type, as Quicken's reports do.
  The rest are what Quicken calls separate accounts. Investment accounts that track only
  holdings (`ZSIMPLEINVESTING`) are left out too. Category type 0 (transfers, adjustments,
  share trades) never counts, except Uncategorized.
  `tools.countedAccounts` holds that rule for every summing tool.
- Gains on sales come from `ZLOTMOD` (a lot's units and cost before and after each trade). Only
  `cash_flow` reports them, as `realized_gain`, a part of `income`.
- CI's smoke test lists every tool name; add new ones in `.github/workflows/ci.yml`.
- The version lives in two places that must match: `build.zig.zon` and
  `mcp.server_version`. `build.zig` fails the build when they differ. The README badge,
  `llms.txt` and `llms-full.txt` repeat it; only CI (`.github/workflows/ci.yml`) checks
  those, not `zig build`.
- Pushing a `v*` tag publishes a release (`.github/workflows/release.yml`), with that
  version's `CHANGELOG.md` section as its notes. Its Zig version and checksum must match
  `ci.yml`.
- `README.md` is the full reference, and `llms.txt` and `llms-full.txt` summarise it for
  language models. A change to a tool's arguments, result or counting rules updates all
  three. The README's tool examples are real output for the fixture; keep them true.

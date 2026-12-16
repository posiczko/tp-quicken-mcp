# Changelog

Notable changes to this project. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.11.0] - 2026-12-16

### Added

- `list_accounts` has `separate`, true for the accounts Quicken keeps apart from
  its totals, so that a net worth worked out from the balances can leave them
  out as Quicken does.

## [0.10.0] - 2026-12-16

### Added

- `cash_flow` has `realized_gain`, gains less losses on selling investments.

### Changed

- `income` and `net` in `cash_flow` include `realized_gain`, as Quicken's
  category report does.

## [0.9.1] - 2026-12-16

### Fixed

- Spending, income and budget totals leave out investment accounts that Quicken
  tracks by holdings only, as its reports do. Since 0.8.1 their deposits,
  withdrawals and dividends counted as spending and income. Naming such an
  account still includes it. Balances and holdings are not affected.

## [0.9.0] - 2026-12-16

Do not use 0.8.1. This version includes its fixes, which bring spending, income
and budget totals into line with Quicken's reports and budget window; they are
listed under 0.8.1 in `CHANGELOG.md`.

### Added

- `list_accounts` has `balance`, the balance in Quicken's sidebar, for every
  account. For investment accounts it includes holdings. `institution_balance`,
  what the bank last reported, is unchanged.

### Fixed

- Buying and selling shares is neither spending nor income. 0.8.1 began to count
  investment accounts and took every purchase for spending and every sale for
  income. Dividends and interest are still income.
- `list_portfolio` counts the shares in an option's contracts, as Quicken does.
  It used to count contracts, which made the market value 100 times too small
  for a standard option and its gain wrong.
- `list_portfolio` gives the gain on a short position. It used to be null.

## [0.8.1] - 2026-12-16

### Fixed

- `spending_by_category`, `spending_over_time`, `cash_flow` and
  `budget_vs_actual` count by default every account except Quicken's
  separate accounts, and so agree with its category report. They used to count
  all checking and credit card accounts, separate ones included, and no savings
  accounts. `account_types` and `account_names` work as before.
- Money out on an income category lowers income, as in Quicken's reports. It used
  to count as spending.
- `budget_vs_actual` agrees with Quicken's budget window. In 0.8.0 its figures
  could be far off:
  - A parent category's own target counts even when it is 0 or less than its
    subcategories add up to. 0.8.0 used the larger of the two.
  - Categories that are not in the budget no longer count towards `total`.

### Added

- `budget_vs_actual` returns `not_in_budget`, the spending on categories that
  the budget does not have.
- A GitHub Actions workflow builds and publishes a release, with a checksum,
  when a version tag is pushed.

## [0.8.0] - 2026-12-16

### Added

- `list_budgets` lists the budgets in the file and the months each one covers.
- `budget_vs_actual` compares a budget's spending targets with actual spending,
  by category, for any run of whole months.

## [0.7.0] - 2026-12-16

### Added

- `tp_quicken_mcp --version` prints the name and version and exits.
- A GitHub Actions workflow checks formatting, runs the tests, builds the server
  and smoke-tests it on Apple Silicon macOS. It also checks that the version in
  the README, `llms.txt` and `llms-full.txt` matches the package.
- Git hooks scan for secrets and check formatting before a commit.

### Fixed

- `list_quickfill_rules` leaves out rules deleted in Quicken, which keeps their
  rows.
- `search_payees` leaves out payees that were merged away or deleted in Quicken.

## [0.6.0] - 2026-12-08

### Added

- `list_renaming_rules` lists the rules Quicken uses to rename downloaded payees.
- `list_quickfill_rules` lists the QuickFill rules with their splits. It has a
  row limit and an `offset` for reading the rest.

## [0.5.0] - 2026-12-08

### Added

- `query_transactions` filters on `reconcile_status`, `check_number` and
  `is_transfer`.
- MIT license.

## [0.4.0] - 2026-12-07

### Added

- `spending_over_time` gives spending per month or year, optionally broken down
  by category level.
- `search_payees` finds payees by name.
- `list_portfolio` lists investment holdings with their latest stored quote.

## [0.3.0] - 2026-12-07

### Added

- `cash_flow` gives income, spending and net per month or year and currency.
- `query_transactions` rows have `is_transfer`, `check_number` and
  `reconcile_status`.

## [0.2.0] - 2026-12-07

### Added

- `spending_by_category` takes a `category` argument that narrows it to one
  branch, and its rows report `refunds`.

### Changed

- **Breaking:** `spending_by_category` takes `level` in place of `group_by`.
- **Breaking:** `query_transactions` returns an object with `transactions`,
  `total_rows`, `truncated` and per-currency `totals`, where it used to return
  an array.
- **Breaking:** arguments a tool does not know are errors. They used to be
  ignored.
- `query_transactions` and `list_categories` return each category's full path,
  and the `category` filter covers the whole branch.
- Refunds on expense categories are netted against spending.

### Fixed

- Spending in categories nested more than two levels deep is rolled up
  correctly.
- A read that meets Quicken's write lock says that Quicken is saving, where it
  used to say that the file was locked.

## [0.1.0] - 2026-12-07

Initial version, with `list_accounts`, `list_categories`, `query_transactions`
and `spending_by_category`, a local audit log of tool calls, and install steps
for Claude Code, Claude Desktop and ChatGPT.

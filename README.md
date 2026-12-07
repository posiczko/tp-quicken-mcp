# tp-quicken-mcp

A [Model Context Protocol](https://modelcontextprotocol.io) (MCP) server for
[Quicken for Mac](https://www.quicken.com/mac). It lets an MCP client such as
Claude Code, Claude Desktop or ChatGPT read your accounts, categories and
transactions. The server is a single Zig binary of about 2 MB, with SQLite linked
in statically, no runtime and no package dependencies.

**It only reads.** The Quicken database is opened read-only, and no tool
changes anything.

## Contents

- [Requirements](#requirements)
- [Build and install](#build-and-install)
- [Client configuration](#client-configuration)
- [Using the server](#using-the-server)
- [Environment variables](#environment-variables)
- [Audit log](#audit-log)
- [Tool reference](#tool-reference)
- [How the numbers are counted](#how-the-numbers-are-counted)
- [Verify by hand](#verify-by-hand)
- [Design decisions](#design-decisions)
- [Credits](#credits)
- [License](#license)

## Requirements

- macOS with Quicken for Mac. On Intel Macs, Homebrew lives in `/usr/local`, so
  build with `-Dsqlite-prefix=/usr/local/opt/sqlite`.
- [Zig](https://ziglang.org) 0.17.1 (`brew install zig`).
- SQLite 3.44 or newer from Homebrew (`brew install sqlite`). It is linked in
  statically at build time, so the built binary doesn't need Homebrew.
- **Quicken must be running with the file open.** While Quicken is closed, a
  `.quicken` bundle's `data` file is a small stub and the real data is
  encrypted. The server then answers every tool call with "the Quicken data is
  locked". Open the file in Quicken and ask again. The server notices when
  Quicken opens or closes the file, so it doesn't need a restart.

## Build and install

Run these from the repository root.

| Command | Effect |
|---|---|
| `zig build -Doptimize=safe` | Builds `zig-out/bin/tp_quicken_mcp` |
| `zig build test --summary all` | Runs the unit tests of the server and of the configuration helper |
| `zig build run` | Builds and runs the server on stdio |
| `zig build install-local -Doptimize=safe` | Copies the binary to `$HOME/.local/bin/tp_quicken_mcp` |
| `zig build uninstall-local` | Removes it from `$HOME/.local/bin` |
| `zig build install-claude-code -Doptimize=safe` | Installs the binary and registers it with a client; see [Client configuration](#client-configuration) |
| `zig build clean` | Removes `zig-out` and `.zig-cache` |

`install-local` is enough when you register the server by hand or with a client
that has no install step. The binary has no runtime dependencies, so the copy
in `~/.local/bin` keeps working if you delete the checkout or uninstall
Homebrew's SQLite.

To link a SQLite other than Homebrew's, pass its prefix:
`zig build -Dsqlite-prefix=/path/to/sqlite`. The build expects
`<prefix>/lib/libsqlite3.a`.

## Client configuration

The install steps register the server with an MCP client. They take the entry
from `config/mcp.json`, which holds the path to your Quicken file and is not
committed. Create it first:

```bash
cp config/mcp.example.json config/mcp.json
# then set QUICKEN_DB_PATH in config/mcp.json to your .quicken file
```

| Client | Install | Uninstall | What it does |
|---|---|---|---|
| Claude Code | `zig build install-claude-code -Doptimize=safe` | `zig build uninstall-claude-code` | Runs `claude mcp add-json --scope user` |
| Claude Desktop | `zig build install-claude-desktop -Doptimize=safe` | `zig build uninstall-claude-desktop` | Edits `claude_desktop_config.json`; restart Claude afterwards |
| ChatGPT desktop and Codex CLI | `zig build install-chatgpt -Doptimize=safe` | `zig build uninstall-chatgpt` | Edits `~/.codex/config.toml` (or `$CODEX_HOME`) |

Each install step first runs `install-local`, so the client always starts
`~/.local/bin/tp_quicken_mcp`. A config file is backed up to `<file>.bak` before
it is changed, and the other servers in it are kept.

To register by hand with Claude Code:

```bash
claude mcp add --scope user quicken \
  -e QUICKEN_DB_PATH="/Users/you/Documents/Your Finances.quicken" \
  -- /Users/you/.local/bin/tp_quicken_mcp
```

## Using the server

1. Open your file in Quicken. The server reads the live database, which exists
   only while Quicken has the file open.
2. Start a new client session. A Claude Code session that was already open
   does not see a newly registered server. In Claude Code, `/mcp` shows the
   server's status and its eight tools, and `claude mcp list` shows
   `quicken: ✔ Connected`.
3. Ask in plain language. For example:
   - "List my accounts with their bank balances."
   - "What did I spend by category last month?"
   - "What were my income and spending each month this year?"
   - "How has my grocery spending changed month by month since January?"
   - "How do I have Trader Joe's spelled in my payees?"
   - "What do I hold in my brokerage account, and what is it worth?"
   - "Show my restaurant transactions over $50 this year."
   - "Find every transaction mentioning Costco since June."
   - "Which business expense categories do I have?"

If Quicken is closed, every tool answers "the Quicken data is locked" instead of
failing. Open the file and ask again; the server needs no restart.

## How the numbers are counted

These rules were checked against a real Quicken file, and
[ADR 0001](docs/adr/0001-native-read-only-quicken-mcp-v1.md) records why each
one was chosen.

- **Dates.** Quicken stores each transaction's date at 12:00 UTC, so the date
  the server reports is the date Quicken shows, in any time zone from UTC−12
  to UTC+11.
- **Spending** is money out (negative splits) minus refunds, in checking and
  credit card accounts by default. It leaves out:
  - transfers between accounts;
  - card bills paid from checking (Quicken's built-in Transfer → Credit Card
    Payment category), whose purchases are already counted on the card;
  - balance adjustments (the built-in Adjustment category);
  - scheduled reminders that have not happened yet;
  - transactions marked as excluded from reports.
- **What the server cannot tell apart.** A card payment filed under one of your
  own categories, or left in Uncategorized, looks like a purchase and is
  counted. Recategorize it in Quicken as Credit Card Payment to drop it from
  spending.
- **Income** is every other counted amount coming in: paychecks, interest,
  deposits with no category. Deposits with no category are also reported
  apart as `uncategorized_income`, and on a credit card they are left out. `cash_flow` applies the same exclusions as
  spending, so a transfer in is not income, and its `spending` figure equals
  `spending_by_category` for the same dates and accounts.
- **Categories are a tree.** A category's total includes everything beneath
  it, however deep, and a category filter matches the whole branch.
- **Totals do not depend on the row limit.** `query_transactions` reports the
  count and sum of every match next to the rows it returns.
- **Currencies** are never added together: each currency gets its own row, and
  amounts are not converted.
- **Business categories** (Quicken's business expense and business income) are
  reported as `business_expense` and `business_income`. They are included
  when you filter categories by `expense` or `income`, and counted in spending
  like any other expense.
- **Balances** in `list_accounts` are the ones your bank last reported, with
  their date. They are never computed from transactions, and they are null
  for accounts not connected to a bank.

## Environment variables

| Variable | Meaning |
|---|---|
| `QUICKEN_DB_PATH` | The Quicken file: a `.quicken` bundle, or the `data` file inside it. The `--db <path>` argument overrides it. |
| `TP_QUICKEN_MCP_AUDIT` | `0`, `false` or `no` turns the audit log off. It is on by default. |
| `TP_QUICKEN_MCP_AUDIT_FILE` | An absolute path for the audit log, instead of the default. |
| `XDG_STATE_HOME` | Base directory of the default audit log location. |

The server starts without a configured file. Tool calls then answer with
"no Quicken file is configured". When the server starts, it prints one line to
stderr with the SQLite version, whether a file is configured, and the audit
log path.

## Audit log

Every tool call is appended as one JSON line to
`~/.local/state/tp-quicken-mcp/audit.log` (`$XDG_STATE_HOME/tp-quicken-mcp/`
when that is set). The file has mode `0600` and its directory `0700`. A line
holds the time, tool, arguments, outcome and duration. **Results are logged only
as their size and row count**, so balances, payees and amounts never reach the
log:

```json
{"ts":"2026-12-07T16:31:05Z","tool":"list_accounts","args":{},"outcome":"ok","result":{"bytes":812,"items":6},"ms":2}
```

The log rotates at 10 MB and keeps `audit.log.1` and `audit.log.2`. A problem
writing it never fails a tool call. See [ADR 0002](docs/adr/0002-audit-log-of-tool-calls.md).

## Tool reference

Each tool returns JSON as its text result: an array of objects, or for
`query_transactions` and `search_payees` an object that holds one. A failure is a result with
`isError: true` and a message that starts with `Error:`; see
[Error messages](#error-messages).

### Conventions

- **Dates** are `YYYY-MM-DD`, inclusive, with day boundaries in UTC (as in the
  reference server). A transaction's date is its posted date, or its entered
  date when there is no posted date.
- **Amounts** are negative for money out and are rounded to cents.
- **Text filters** match anywhere in the field, literally (`%` and `_` have no
  special meaning). Case is ignored for ASCII letters only, so `café` matches
  `Café` but `CAFÉ` does not.
- **Arguments are forgiving.** Numbers may be sent as strings, and lists may be
  sent as JSON arrays, as JSON-encoded strings, or as comma-separated strings.
  Empty strings count as absent.

### `list_accounts`

| Argument | Type | Meaning |
|---|---|---|
| `account_type` | string | Only this type, ignoring case: `CHECKING`, `SAVINGS`, `CREDITCARD`, `INVESTMENT`, … |

Each row has `id`, `name`, `type`, `currency`, `active`, `closed`,
`institution_balance` and `balance_as_of`. The balance is the one your bank last reported, with its date.
It is `null` for accounts that are not connected to a bank, and it is never
computed from transactions.

### `list_categories`

| Argument | Type | Meaning |
|---|---|---|
| `type` | `expense`, `income`, `business_expense` or `business_income` | Only categories of this type. `expense` and `income` include their business counterparts. |

Categories form a tree that can be several levels deep. Each row has `id`,
`name`, `internal_name`, `type`, `parent_category`, `path` (from the top, such
as `Food & Dining > Groceries`) and `depth` (1 for a top-level category). Each
category is followed by everything beneath it. The type is `expense`, `income`,
`business_expense`, `business_income`, or `other` for Quicken's built-in groups
(Transfer, Adjustment, Investments and Uncategorized). User tags are not
categories and are not listed.

### `query_transactions`

| Argument | Type | Meaning |
|---|---|---|
| `start_date`, `end_date` | `YYYY-MM-DD` | Date range, inclusive |
| `account_types` | list of strings | Only these account types |
| `account_names` | list of strings | Only these accounts, by exact name |
| `min_amount`, `max_amount` | number | Split amount bounds (`max_amount: -100` means outflows of 100 or more) |
| `payee_search` | string | Payee contains this |
| `category` | string | Category path contains this: that category and everything beneath it |
| `text` | string | Payee, transaction note or split note contains this |
| `limit` | integer 1–1000 | Maximum rows returned (default 100) |

The result is an object, so that a row limit can never hide the real total:

```json
{
  "total_rows": 258,
  "truncated": true,
  "totals": [{"currency": "USD", "amount": -1234.56, "rows": 258, "transactions": 250}],
  "transactions": [{"transaction_id": 1, "posted_date": "2026-11-28", "…": "…"}]
}
```

- `transactions` holds at most `limit` rows, newest first.
- `total_rows` counts every match, and `truncated` is true when some were cut
  off by `limit`.
- `totals` sums **every** matching row, per currency. Use it for sums; do not
  add up `transactions`, which may be incomplete.

There is one row per split, so a split transaction appears once per category.
Each row has `transaction_id`, `posted_date`, `account_name`, `account_type`,
`currency`, `payee`, `category`, `parent_category`, `category_path`, `amount`,
`note` (the whole transaction's memo), `split_note` (that split's memo),
`check_number`, `reconcile_status` and `is_transfer`.

- `check_number` is text, or null when the transaction has none.
- `reconcile_status` is `reconciled`, `cleared` (matched to the bank but not
  yet reconciled) or `uncleared`.
- `is_transfer` is true for a move between your own accounts. Such a row is
  listed here and included in `totals`, but it is never counted by
  `spending_by_category` or `cash_flow`.

Scheduled transactions (reminders that have not happened yet) are left out.

### `spending_by_category`

| Argument | Type | Meaning |
|---|---|---|
| `start_date`, `end_date` | `YYYY-MM-DD`, required | Date range, inclusive |
| `account_types` | list of strings | Default `["CHECKING","CREDITCARD"]` |
| `account_names` | list of strings | Accounts by exact name; overrides `account_types` |
| `level` | integer 1–32 | Depth of the category tree to group at. 1 (default) is top-level categories, 2 their subcategories, and so on. |
| `category` | string | Only categories whose path contains this: that category and everything beneath it |

Each row has `category`, `category_path`, `currency`, `total_amount`, `refunds`
and `transaction_count`, largest spending first.

- **Levels.** A row includes everything beneath its category. Spending filed
  on a category shallower than `level` keeps its own row, so rows never
  overlap, and the rows of any level add up to the same total. To drill down,
  raise `level` and name the branch: `{"level": 3, "category": "Housing"}`.
- **Refunds.** `total_amount` is money out minus refunds, as in Quicken's
  reports. A refund is money back on an expense or business expense category,
  and `refunds` shows how much of it the row contains. A row holding only a
  refund has a positive total.
- **Currencies.** Each currency gets its own row, so a category with spending
  in two currencies appears twice and totals never mix currencies.

These are left out:

- transfers between accounts;
- Quicken's built-in Transfer categories, such as Credit Card Payment, since the
  purchases a card bill pays for are already counted on the card;
- balance adjustments (the built-in Adjustment category);
- scheduled transactions and transactions excluded from reports;
- money coming in on anything but an expense category, such as income.

Spending with no category is kept as `(Uncategorized)`. Quicken's own
Uncategorized category is kept too, because it holds real purchases.

### `spending_over_time`

| Argument | Type | Meaning |
|---|---|---|
| `start_date`, `end_date` | `YYYY-MM-DD`, required | Date range, inclusive |
| `period` | `month` or `year` | Size of each row's period (default `month`) |
| `account_types` | list of strings | Default `["CHECKING","CREDITCARD"]` |
| `account_names` | list of strings | Accounts by exact name; overrides `account_types` |
| `level` | integer 1–32 | Break each period down by category at this depth of the tree. Omit for one row per period. |
| `category` | string | Only categories whose path contains this: that category and everything beneath it |

Each row has `period`, `currency`, `total_amount`, `refunds` and
`transaction_count`, oldest period first. With `level`, each row also has
`category` and `category_path`, and a period's rows are ordered largest
spending first.

Spending is counted exactly as in `spending_by_category`, so for the same
dates, accounts and `category` the rows add up to the same total. A period
with no spending has no row. Use `cash_flow` when you want income next to
spending.

### `cash_flow`

| Argument | Type | Meaning |
|---|---|---|
| `start_date`, `end_date` | `YYYY-MM-DD`, required | Date range, inclusive |
| `period` | `month` or `year` | Size of each row's period (default `month`) |
| `account_types` | list of strings | Default `["CHECKING","CREDITCARD"]` |
| `account_names` | list of strings | Accounts by exact name; overrides `account_types` |

Each row has `period` (`2026-11`, or `2026` by year), `currency`, `income`,
`uncategorized_income`, `spending`, `net` and `transaction_count`, oldest
period first.

- **Spending** is negative and is counted exactly as in
  `spending_by_category`: money out minus refunds, with the same things left
  out. For the same dates and accounts the two tools give the same total.
- **Income** is every other counted amount: money in on an income category,
  a business income category or no category.
- **Uncategorized income.** `uncategorized_income` is the part of `income`
  that has no category (none at all, or Quicken's Uncategorized). The server
  cannot tell whether such a deposit is income or a transfer that was not
  marked as one, so treat it as unverified. Categorize it in Quicken to settle
  it.
- **Credit cards.** Money in with no category on a credit card account is a
  payment or a credit, never income. It is left out of `income` and `net`.
- **Net** is `income` plus `spending`.
- **Partial periods.** A range that starts or ends inside a month gives a row
  for the part of that month it covers.
- **Quiet periods.** A period with no counted transactions has no row.
- **Accounts.** The default leaves out savings and investment accounts, so
  interest paid there is not in `income` unless you name those accounts. A
  transfer into checking is never income, whichever accounts you name.
- **Currencies.** Each currency gets its own row.

### `search_payees`

| Argument | Type | Meaning |
|---|---|---|
| `query` | string, required | Text the payee name must contain, ignoring case |
| `limit` | integer 1–500 | Maximum rows returned (default 50) |

The result is an object with `payees`, `total_rows` and `truncated`, like
`query_transactions`. Each payee has `payee`, `transaction_count` and
`last_transaction_date`, most used first. Scheduled transactions are not
counted, so a payee used only by a reminder has a count of 0.

Quicken keeps one payee per spelling a bank has sent, so one merchant often
appears under several names. Search first, then pass the common part of the
name to `query_transactions` as `payee_search`.

### `list_portfolio`

| Argument | Type | Meaning |
|---|---|---|
| `account_names` | list of strings | Only these accounts, by exact name |

One row per security per account: `account`, `security`, `ticker`, `currency`
(the account's), `shares`, `cost_basis`, `price`, `price_date`,
`market_value`, `gain_loss` and `gain_loss_pct`.

- **Prices are stored quotes, not live ones.** `price` is the latest closing
  price Quicken has saved, and `price_date` says how old it is. Both are null,
  with `market_value`, when Quicken has no quote for the security.
- **Gains need a cost basis.** `gain_loss` and `gain_loss_pct` are null unless
  the cost basis is positive, because a zero usually means it was never
  recorded.
- **Not an account balance.** Holdings are built from tax lots, so cash in the
  account and positions without lots are missing. For a balance, use
  `list_accounts`.
- **Shares times price** is wrong for options and bonds, which need a contract
  multiplier or face value.
- A negative share count is a short position and is kept.

### Error messages

| Message | Meaning |
|---|---|
| `no Quicken file is configured` | Set `QUICKEN_DB_PATH` or pass `--db`. |
| `the configured Quicken file was not found` | The path does not exist. |
| `the Quicken data is locked` | Quicken is not running with this file open. Open it and ask again. |
| `Quicken is saving its data right now` | A read met a save in progress. Ask again. |
| `unknown argument '…'. Valid arguments: …` | A misspelled or unsupported argument. It is rejected, because a filter that was silently dropped would return everything. |

## Verify by hand

The server speaks newline-delimited JSON-RPC on stdin and stdout, so you can
drive it with `printf`:

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_accounts","arguments":{}}}' \
| TP_QUICKEN_MCP_AUDIT=0 QUICKEN_DB_PATH="/path/to/Your Finances.quicken" zig-out/bin/tp_quicken_mcp
```

With Quicken closed, the third answer is the "data is locked" error. With the
file open in Quicken, it lists your accounts.

## Design decisions

Recorded as ADRs in [`docs/adr/`](docs/adr/):
[0001](docs/adr/0001-native-read-only-quicken-mcp-v1.md) covers the design and
its amendment, and [0002](docs/adr/0002-audit-log-of-tool-calls.md) covers the
audit log.

## Credits

- [dweekly/quicken-mac-mcp](https://github.com/dweekly/quicken-mac-mcp) (MIT),
  for the Quicken for Mac schema knowledge and the SQL that the tools port.
- [sgoley/quicken-mcp-server](https://github.com/sgoley/quicken-mcp-server),
  for the ideas of account balances and a free-text search.
- The SQLite wrapper, MCP layer, argument parsing, audit log and install steps
  come from the sibling projects tp-things3-mcp and tp-imap-mcp.

## License

Copyright Pawel Osiczko. The repository does not yet contain a license file.

The SQL ported from dweekly/quicken-mac-mcp is used under the MIT License; its
notice is in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

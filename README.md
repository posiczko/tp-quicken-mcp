<div align="center">

# tp-quicken-mcp

![Version](https://img.shields.io/badge/Version-0.11.0-1565C0?style=for-the-badge)
![Zig](https://img.shields.io/badge/Zig-0.17.1-F7A41D?style=for-the-badge&logo=zig&logoColor=white)
![SQLite](https://img.shields.io/badge/SQLite-linked_statically-003B57?style=for-the-badge&logo=sqlite&logoColor=white)
![MCP](https://img.shields.io/badge/MCP-stdio-6E56CF?style=for-the-badge)
![macOS](https://img.shields.io/badge/macOS-Quicken_for_Mac-000000?style=for-the-badge&logo=apple&logoColor=white)
![Read-only](https://img.shields.io/badge/Access-read--only-2E7D32?style=for-the-badge)
![License](https://img.shields.io/badge/License-MIT-lightgrey?style=for-the-badge)

**A read-only MCP server that lets Claude and other AI clients answer questions about your Quicken for Mac data.**

<a href="#quick-start">Quick Start</a> · <a href="#features">Features</a> · <a href="#tools-at-a-glance">Tools</a> · <a href="#tool-reference">Reference</a> · <a href="#limitations">Limitations</a> · <a href="#roadmap">Roadmap</a>

</div>

<!-- Preview image or GIF goes here once one exists. -->

## Concept

> Ask about your own money in plain language, and get answers computed from
> your Quicken file by rules you can read, without giving anything the power
> to change that file.

`tp-quicken-mcp` is a [Model Context Protocol](https://modelcontextprotocol.io)
(MCP) server for [Quicken for Mac](https://www.quicken.com/mac). An MCP client
such as Claude Code, Claude Desktop or ChatGPT starts it, and through it reads
your accounts, categories, payees, transactions and holdings. The server is one
Zig binary of about 2 MB, with SQLite linked in statically, no runtime and no
package dependencies.

> [!NOTE]
> **It only reads.** The Quicken database is opened read-only, no tool changes
> anything, and the server makes no network requests.

> [!IMPORTANT]
> The server itself keeps your data on your Mac. The **client** you connect it
> to does not: what a tool returns goes to that client and to the AI model
> behind it. Connect it only to clients you trust with your finances.
>
> **Use it at your own risk.** There is no warranty of any kind, express or
> implied. See the [Disclaimer](#disclaimer).

## Support This Project

If you find this project helpful, consider supporting its development:

[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/posiczko)

## Features

| Feature | Description |
|---------|-------------|
| Twelve read-only tools | Accounts, categories, transactions, payees, spending by category, spending over time, cash flow, budgets, investment holdings, and the renaming and QuickFill rules |
| Counting rules checked on a real file | Transfers, card payments, balance adjustments, scheduled reminders and report-excluded transactions are left out of spending and income; refunds are netted |
| Category tree | Categories nest several levels deep; totals roll up to any level and filters cover a whole branch |
| Totals that survive a row limit | List tools report how many rows matched and the sum of all of them, so a truncated list cannot be mistaken for the whole |
| Currencies kept apart | Every sum is per currency; nothing is converted |
| Strict arguments | A misspelled argument is an error, not a silently ignored filter |
| Follows Quicken | Notices when Quicken opens, closes or saves the file; never needs a restart |
| Audit log | Every tool call is logged with its arguments, never with its results |
| One static binary | No Node, no Python, no package dependencies; SQLite is linked in |
| One-step client setup | Build steps register the server with Claude Code, Claude Desktop and ChatGPT/Codex |

## Quick Start

From the repository root, with Zig 0.17.1 and Homebrew's SQLite installed:

```bash
cp config/mcp.example.json config/mcp.json   # then set QUICKEN_DB_PATH in it
zig build install-claude-code -Doptimize=safe
```

Then open your file in Quicken, start a **new** Claude Code session and ask
"List my accounts with their balances."

<details>
<summary>Other clients, and what the two commands do</summary>

- `config/mcp.json` is git-ignored. It holds the path to your `.quicken` file.
- `install-claude-code` builds the server, copies it to
  `~/.local/bin/tp_quicken_mcp` and registers it with Claude Code at user scope
  under the name `quicken`.
- For Claude Desktop use `zig build install-claude-desktop -Doptimize=safe`,
  and for ChatGPT desktop or the Codex CLI
  `zig build install-chatgpt -Doptimize=safe`.
- See [Client configuration](#client-configuration) for details and for
  registering by hand.

</details>

## Contents

- [Requirements](#requirements)
- [Download a release](#download-a-release)
- [Build and install](#build-and-install)
- [Client configuration](#client-configuration)
- [Using the server](#using-the-server)
- [Tools at a glance](#tools-at-a-glance)
- [How the numbers are counted](#how-the-numbers-are-counted)
- [Tool reference](#tool-reference)
- [Error messages](#error-messages)
- [Command line and environment variables](#command-line-and-environment-variables)
- [Audit log](#audit-log)
- [Privacy and security](#privacy-and-security)
- [How it works](#how-it-works)
- [Limitations](#limitations)
- [Troubleshooting](#troubleshooting)
- [Verify by hand](#verify-by-hand)
- [Development](#development)
- [Roadmap](#roadmap)
- [Contributing](#contributing)
- [Design decisions](#design-decisions)
- [Credits](#credits)
- [Disclaimer](#disclaimer)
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

## Download a release

[Releases](https://github.com/posiczko/tp-quicken-mcp/releases) have a built
binary for Apple Silicon Macs, so you need neither Zig nor Homebrew. Download the
`.tar.gz` and `SHA256SUMS` into the same folder, then run this there:

```bash
shasum -a 256 -c SHA256SUMS          # must say OK
mkdir tp-quicken-mcp
tar -xzf tp-quicken-mcp-*-macos-arm64.tar.gz -C tp-quicken-mcp
mkdir -p ~/.local/bin
cp tp-quicken-mcp/tp_quicken_mcp ~/.local/bin/
xattr -d com.apple.quarantine ~/.local/bin/tp_quicken_mcp
~/.local/bin/tp_quicken_mcp --version
```

The binary is not notarized by Apple, so macOS may refuse to open it. The
`xattr` line removes the mark that macOS puts on downloaded files, which is what
triggers the block. Run it only after the checksum says `OK`. If it answers
`No such xattr`, the mark was not there and nothing needs doing.

Then register the server with your client, as in
[Editing a client's config file by hand](#editing-a-clients-config-file-by-hand).
The `zig build install-…` steps need a checkout of the source.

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

Without `HOME` set, building and testing still work, and the install and
uninstall steps fail with a message saying so.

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

`config/mcp.example.json` shows the shape of the entry. The install steps
replace its `@TP_QUICKEN_MCP@` placeholder with the installed binary's path:

```json
{
  "mcpServers": {
    "quicken": {
      "command": "@TP_QUICKEN_MCP@",
      "env": {
        "QUICKEN_DB_PATH": "/Users/you/Documents/Your Finances.quicken"
      }
    }
  }
}
```

### Editing a client's config file by hand

To write the entry yourself, use the real path to the binary. Both paths must
be absolute; `~` is not expanded.

**Claude** (Claude Code and Claude Desktop) reads JSON:

```json
{
  "mcpServers": {
    "quicken": {
      "command": "/Users/you/.local/bin/tp_quicken_mcp",
      "env": {
        "QUICKEN_DB_PATH": "/Users/you/Documents/Your Finances.quicken"
      }
    }
  }
}
```

Where it goes:

| File | Client and scope |
|---|---|
| `~/.claude.json` | Claude Code, every project. Add `quicken` to the top-level `mcpServers` object; the file holds other settings, so keep the rest. |
| `.mcp.json` in a project's root | Claude Code, that project only. The file is normally committed, so leave your Quicken path out of a shared repository. |
| `~/Library/Application Support/Claude/claude_desktop_config.json` | Claude Desktop. Restart Claude afterwards. |

If the file already has an `mcpServers` object, add only the `"quicken"` entry
to it.

**ChatGPT desktop and Codex CLI** read TOML from `~/.codex/config.toml` (or
`$CODEX_HOME/config.toml`). Append these two tables, which are what
`install-chatgpt` writes:

```toml
[mcp_servers.quicken]
command = "/Users/you/.local/bin/tp_quicken_mcp"

[mcp_servers.quicken.env]
QUICKEN_DB_PATH = "/Users/you/Documents/Your Finances.quicken"
```

For either client, other [environment variables](#command-line-and-environment-variables)
go in `env` beside `QUICKEN_DB_PATH`.

## Using the server

1. Open your file in Quicken. The server reads the live database, which exists
   only while Quicken has the file open.
2. Start a new client session. A Claude Code session that was already open
   does not see a newly registered server. In Claude Code, `/mcp` shows the
   server's status and its twelve tools, and `claude mcp list` shows
   `quicken: ✔ Connected`.
3. Ask in plain language; the client picks the tool.

| Ask | Tool |
|---|---|
| "Are my renaming rules set up correctly?" | `list_renaming_rules` |
| "Evaluate my QuickFill rules and suggest improvements" | `list_quickfill_rules` |
| "List my accounts with their balances." | `list_accounts` |
| "What is my net worth?" | `list_accounts` |
| "Which business expense categories do I have?" | `list_categories` |
| "Show my restaurant transactions over $50 this year." | `query_transactions` |
| "Find every transaction mentioning Costco since June." | `query_transactions` |
| "What in my checking account is not reconciled yet?" | `query_transactions` |
| "Who did I write check 1042 to?" | `query_transactions` |
| "List the transfers between my accounts last month." | `query_transactions` |
| "How do I have Trader Joe's spelled in my payees?" | `search_payees` |
| "What did I spend by category last month?" | `spending_by_category` |
| "Break down my housing costs this year by subcategory." | `spending_by_category` |
| "How has my grocery spending changed month by month since January?" | `spending_over_time` |
| "What were my income and spending each month this year?" | `cash_flow` |
| "What do I hold in my brokerage account, and what is it worth?" | `list_portfolio` |
| "Why does this payee show up as Whole Foods?" | `list_renaming_rules` |
| "Which category does Quicken fill in for Costco?" | `list_quickfill_rules` |
| "Which budgets do I have, and for which years?" | `list_budgets` |
| "Am I over budget this month, and where?" | `budget_vs_actual` |
| "How did I do against my budget last year?" | `budget_vs_actual` |
| "How much of my grocery budget is left this month?" | `budget_vs_actual` |
| "Which housing subcategories went over budget in the first quarter?" | `budget_vs_actual` |
| "What did I spend money on that I had not budgeted for?" | `budget_vs_actual` |

Here are some other questions that are useful for exploring your data:

_Cleaning up your records_
* Which uncategorized transactions are the largest this year?
* Which payments or transfers are being counted as spending or income by mistake?
* Are there any duplicate transactions?
* What haven't I reconciled in my ABC checking account?

_Spending_
* What subscriptions am I paying for, and what do they cost per year?
* How does my spending this year compare with last year, by category?
* Which categories have grown the most since 2023?
* How much did I spend on restaurants each month this year?
* What were my 20 largest purchases this year? 
* Which budgets do I have, and for which years?
* Which payees have I spent money on?
* Which categories have I spent money on?
* Which accounts have I spent money from?

_Income and cash flow_
* Did I spend more than I earned this year, and in which months?
* How much rent did I receive this year, and what did the rental cost me?
* How much did I gain or lose on investment sales this year?

_Taxes_
* What were my business expenses this year, by category?
* Which business subscriptions are filed under personal expenses?
* How much did I pay toward health insurance and medical costs?

_Budget_
* Which categories went over budget, and by how much?
What am I spending on that isn't in my budget?
Based on the last 12 months, what would a realistic 2027 budget look like?

_Investments_
* What are my largest holdings, and what percentage of the portfolio does each represent?
* Which holdings are losing money?

These are questions to type, not MCP prompts. The server offers tools only, so a
client shows no prompts or slash commands for it.

If Quicken is closed, every tool answers "the Quicken data is locked" instead of
failing. Open the file and ask again; the server needs no restart.

## Tools at a glance

| Tool | Answers | Result |
|---|---|---|
| [`list_accounts`](#list_accounts) | Which accounts are there, and what is in them? | array |
| [`list_categories`](#list_categories) | What is the category tree? | array |
| [`query_transactions`](#query_transactions) | Which transactions match these filters, and what do they add up to? | object with rows and totals |
| [`search_payees`](#search_payees) | How is this merchant spelled, and how often is it used? | object with rows and count |
| [`spending_by_category`](#spending_by_category) | Where did the money go in this period? | array |
| [`spending_over_time`](#spending_over_time) | How did spending change month by month, in all or by category? | array |
| [`cash_flow`](#cash_flow) | What came in, what went out, and what is the net, per month or year? | array |
| [`list_portfolio`](#list_portfolio) | What do I hold, at what cost, and at what stored price? | array |
| [`list_renaming_rules`](#list_renaming_rules) | Which bank names does Quicken rename, and to what? | array |
| [`list_quickfill_rules`](#list_quickfill_rules) | What does Quicken fill in for this payee? | object with rows and count |
| [`list_budgets`](#list_budgets) | Which budgets are there, and for which months? | array |
| [`budget_vs_actual`](#budget_vs_actual) | Where am I over or under budget? | object with rows and total |

Which one to reach for:

- **A total for a period:** `spending_by_category` (by category) or
  `cash_flow` (with income). Do not add up `query_transactions` rows; use its
  `totals`.
- **A trend:** `spending_over_time`, with `level` or `category` to follow one
  part of the tree.
- **Individual transactions:** `query_transactions`. If a merchant filter
  finds nothing, run `search_payees` first to see how the name is spelled.
- **Balances:** `list_accounts`, in its `balance` field.
- **Why a payee has its name or its category:** `list_renaming_rules` for
  the name, `list_quickfill_rules` for the category.
- **Budgets:** `budget_vs_actual`. If it finds none for the months you asked
  about, `list_budgets` shows which months have one.

`spending_by_category`, `spending_over_time` and `cash_flow` share one
definition of what counts, so for the same dates and accounts their spending
figures are equal.

## How the numbers are counted

These rules were checked against a real Quicken file, and
[ADR 0001](docs/adr/0001-native-read-only-quicken-mcp-v1.md) records why each
one was chosen.

- **Dates.** Quicken stores each transaction's date at 12:00 UTC, so the date
  the server reports is the date Quicken shows, in any time zone from UTC−12
  to UTC+11.
- **Accounts.** The sums count every account of any type, hidden and closed ones
  included, except those Quicken keeps as *separate accounts*. Its reports do
  the same ("All accounts (except separate accounts)"). Investment accounts that
  track only holdings, not transactions, are left out too. Such an account
  counts only when you ask for it with `account_types` or `account_names`.
- **Spending** is money out (negative splits) minus refunds. It leaves out:
  - transfers between accounts;
  - card bills paid from checking (Quicken's built-in Transfer → Credit Card
    Payment category), whose purchases are already counted on the card;
  - balance adjustments (the built-in Adjustment category);
  - buying, selling and moving shares (the built-in categories under
    Investments, such as Buy and Sell);
  - scheduled reminders that have not happened yet;
  - transactions marked as excluded from reports.
- **What the server cannot tell apart.** A card payment filed under one of your
  own categories, or left in Uncategorized, looks like a purchase and is
  counted. Recategorize it in Quicken as Credit Card Payment to drop it from
  spending.
- **Income** is every other counted amount: paychecks, interest, deposits with
  no category. Money out on an income category lowers income, as in Quicken's
  reports, and is not spending. Deposits with no category are also reported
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
- **Balances** in `list_accounts` are the ones in Quicken's sidebar. What the
  bank last reported is a separate field, with its date.

## Tool reference

Each tool returns JSON as its text result: an array of objects, or for
`query_transactions`, `search_payees`, `list_quickfill_rules` and
`budget_vs_actual` an object that holds one. A failure is a result with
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
| `account_type` | string | Only this type, ignoring case: `CHECKING`, `SAVINGS`, `CREDITCARD`, `BROKERAGEOTHER`, `RETIREMENTIRA`, `LOAN`, `MORTGAGE`, … Quicken's own names; list all accounts to see yours. |

Each row has `id`, `name`, `type`, `currency`, `active`, `closed`,
`separate`, `balance`, `institution_balance` and `balance_as_of`.

- **`separate` marks Quicken's separate accounts.** Quicken leaves them out of
  its sidebar total and its reports, so leave them out of net worth too.
- **`balance` is the one in Quicken's sidebar:** the account's transactions up
  to today, without scheduled ones. For an investment account it is cash plus
  holdings at their latest stored prices, and `null` when a holding has no
  price. Debts are negative.
- **`institution_balance` is what your bank last reported,** on
  `balance_as_of`. It can be old, it leaves out an investment account's
  holdings, and it is `null` for accounts not connected to a bank.
- **Future-dated transactions are left out of `balance`,** as in Quicken's
  sidebar.

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"account_type": "checking"}
```

Result:

```json
[{"id": 1, "name": "Everyday Checking", "type": "CHECKING", "currency": "USD",
  "active": true, "closed": false, "separate": false, "balance": 2318.0,
  "institution_balance": 1234.56, "balance_as_of": "2024-01-31"}]
```

</details>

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

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"type": "expense"}
```

Result:

```json
[{"id": 10, "name": "Food & Dining", "internal_name": "food", "type": "expense",
  "parent_category": null, "path": "Food & Dining", "depth": 1},
 {"id": 11, "name": "Groceries", "internal_name": "groceries", "type": "expense",
  "parent_category": "Food & Dining", "path": "Food & Dining > Groceries", "depth": 2}]
```

</details>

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
| `reconcile_status` | list of strings | Only rows with one of `reconciled`, `cleared`, `uncleared`; `["cleared","uncleared"]` is everything not yet reconciled |
| `check_number` | string | Only the transaction with exactly this check number (`104` does not match `1042`) |
| `is_transfer` | boolean | `true` for only transfers between your own accounts, `false` to leave them out |
| `limit` | integer 1–1000 | Maximum rows returned (default 100) |

The result is an object, so that a row limit can never hide the real total:

```json
{
  "total_rows": 312,
  "truncated": true,
  "totals": [{"currency": "USD", "amount": -1234.56, "rows": 312, "transactions": 305}],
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

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"start_date": "2024-01-01", "end_date": "2024-01-31", "category": "groceries", "limit": 50}
```

Result:

```json
{"total_rows": 1, "truncated": false,
 "totals": [{"currency": "USD", "amount": -80.0, "rows": 1, "transactions": 1}],
 "transactions": [{"transaction_id": 100, "posted_date": "2024-01-15",
   "account_name": "Everyday Checking", "account_type": "CHECKING", "currency": "USD",
   "payee": "Whole Foods", "category": "Groceries", "parent_category": "Food & Dining",
   "category_path": "Food & Dining > Groceries", "amount": -80.0,
   "note": "weekly shop", "split_note": null,
   "check_number": "1042", "reconcile_status": "reconciled", "is_transfer": false}]}
```

</details>

### `spending_by_category`

| Argument | Type | Meaning |
|---|---|---|
| `start_date`, `end_date` | `YYYY-MM-DD`, required | Date range, inclusive |
| `account_types` | list of strings | Accounts of these types only. Omit to count the accounts in Quicken's reports. |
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

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"start_date": "2023-12-01", "end_date": "2024-01-31", "level": 2}
```

Result:

```json
[{"category": "Groceries", "category_path": "Food & Dining > Groceries", "currency": "USD",
  "total_amount": -110.0, "refunds": 0.0, "transaction_count": 2},
 {"category": "Restaurants", "category_path": "Food & Dining > Restaurants", "currency": "USD",
  "total_amount": -50.5, "refunds": 15.0, "transaction_count": 3}]
```

</details>

### `spending_over_time`

| Argument | Type | Meaning |
|---|---|---|
| `start_date`, `end_date` | `YYYY-MM-DD`, required | Date range, inclusive |
| `period` | `month` or `year` | Size of each row's period (default `month`) |
| `account_types` | list of strings | Accounts of these types only. Omit to count the accounts in Quicken's reports. |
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

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"start_date": "2023-12-01", "end_date": "2024-02-29", "category": "groceries"}
```

Result:

```json
[{"period": "2023-12", "currency": "USD", "total_amount": -30.0, "refunds": 0.0, "transaction_count": 1},
 {"period": "2024-01", "currency": "USD", "total_amount": -80.0, "refunds": 0.0, "transaction_count": 1},
 {"period": "2024-02", "currency": "USD", "total_amount": -60.0, "refunds": 0.0, "transaction_count": 1}]
```

</details>

### `cash_flow`

| Argument | Type | Meaning |
|---|---|---|
| `start_date`, `end_date` | `YYYY-MM-DD`, required | Date range, inclusive |
| `period` | `month` or `year` | Size of each row's period (default `month`) |
| `account_types` | list of strings | Accounts of these types only. Omit to count the accounts in Quicken's reports. |
| `account_names` | list of strings | Accounts by exact name; overrides `account_types` |

Each row has `period` (`2026-11`, or `2026` by year), `currency`, `income`,
`uncategorized_income`, `realized_gain`, `spending`, `net` and
`transaction_count`, oldest period first.

- **Spending** is negative and is counted exactly as in
  `spending_by_category`: money out minus refunds, with the same things left
  out. For the same dates and accounts the two tools give the same total.
- **Income** is every other counted amount: money in on an income category,
  a business income category or no category, minus money out on an income
  category.
- **Uncategorized income.** `uncategorized_income` is the part of `income`
  that has no category (none at all, or Quicken's Uncategorized). The server
  cannot tell whether such a deposit is income or a transfer that was not
  marked as one, so treat it as unverified. Categorize it in Quicken to settle
  it.
- **Gains on sales.** `realized_gain` is the part of `income` that is gains less
  losses on selling investments, as in Quicken's report. It is worked out from
  the cost Quicken stores for each lot, so it is not cash received. Where no
  cost was recorded, the whole sale counts as gain, as it does in Quicken.
  Options that expire or are exercised have no gain of their own.
- **Credit cards.** Money in with no category on a credit card account is a
  payment or a credit, never income. It is left out of `income` and `net`.
- **Net** is `income` plus `spending`.
- **Partial periods.** A range that starts or ends inside a month gives a row
  for the part of that month it covers.
- **Quiet periods.** A period with no counted transactions has no row.
- **Accounts.** Savings and investment accounts count by default, so interest
  and dividends paid there are in `income`. A transfer into checking is never
  income, whichever accounts you name.
- **Currencies.** Each currency gets its own row.

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"start_date": "2024-01-01", "end_date": "2024-03-31"}
```

Result:

```json
[{"period": "2024-01", "currency": "USD", "income": 3000.0, "uncategorized_income": 0.0,
  "realized_gain": 0.0, "spending": -157.75, "net": 2842.25, "transaction_count": 4},
 {"period": "2024-02", "currency": "USD", "income": 0.0, "uncategorized_income": 0.0,
  "realized_gain": 0.0, "spending": -60.0, "net": -60.0, "transaction_count": 1},
 {"period": "2024-03", "currency": "USD", "income": 250.0, "uncategorized_income": 250.0,
  "realized_gain": 0.0, "spending": 0.0, "net": 250.0, "transaction_count": 1}]
```

</details>

### `search_payees`

| Argument | Type | Meaning |
|---|---|---|
| `query` | string, required | Text the payee name must contain, ignoring case |
| `limit` | integer 1–500 | Maximum rows returned (default 50) |

The result is an object with `payees`, `total_rows` and `truncated`, like
`query_transactions`. Each payee has `payee`, `transaction_count` and
`last_transaction_date`, most used first. Scheduled transactions are not
counted, so a payee used only by a reminder has a count of 0. Payees you
merged into another or deleted are left out: Quicken keeps their rows and
marks them, and the tool lists only the ones Quicken shows.

Quicken keeps one payee per spelling a bank has sent, so one merchant often
appears under several names. Search first, then pass the common part of the
name to `query_transactions` as `payee_search`.

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"query": "foods", "limit": 10}
```

Result:

```json
{"total_rows": 1, "truncated": false,
 "payees": [{"payee": "Whole Foods", "transaction_count": 4, "last_transaction_date": "2024-02-01"}]}
```

</details>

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
- **Gains need a cost basis.** `gain_loss` and `gain_loss_pct` are null when
  the cost basis is zero, because that usually means it was never recorded.
- **Not an account balance.** Holdings are built from tax lots, so cash in the
  account and positions without lots are missing. For a balance, use
  `list_accounts`.
- **Options count shares, not contracts,** as in Quicken's portfolio view: one
  contract for 100 shares has `shares` 100.
- **Bonds have not been checked.** Shares times price may be wrong for them.
- A negative share count is a short position. Its cost basis is negative too:
  what selling it brought in.

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"account_names": ["Brokerage"]}
```

Result:

```json
[{"account": "Brokerage", "security": "Acme Index Fund", "ticker": "ACMEX", "currency": "USD",
  "shares": 15.0, "cost_basis": 1600.0, "price": 120.0, "price_date": "2024-02-01",
  "market_value": 1800.0, "gain_loss": 200.0, "gain_loss_pct": 12.5},
 {"account": "Brokerage", "security": "Private Bond", "ticker": null, "currency": "USD",
  "shares": 2.0, "cost_basis": 0.0, "price": null, "price_date": null,
  "market_value": null, "gain_loss": null, "gain_loss_pct": null}]
```

</details>

### `list_renaming_rules`

No arguments. The result is an array with one row per renaming rule, ordered
by `renamed_to`.

A renaming rule turns the name a bank sends into the payee you want to see:
a downloaded transaction whose bank name matches `pattern` gets the payee
`renamed_to`.

| Field | Meaning |
|---|---|
| `pattern` | The text the rule matches |
| `renamed_to` | The payee name it gives the transaction |
| `original_statement_name` | The bank's raw name the rule was made from; null on a `quicken_name` rule |
| `original_quicken_name` | The payee name Quicken showed when the rule was made; null on a `statement_name` rule |
| `rule_type` | Which name the rule matches: `quicken_name` or `statement_name` |
| `last_used_date` | When the rule last renamed something; null if it never has |
| `created_date` | When the rule was made |

- **`rule_type` is inferred.** Quicken stores a number and does not document
  it. On a real file every rule of type 1 carries only a Quicken name and
  every rule of type 2 only a statement name, so the server reports 1 as
  `quicken_name` (the rule matches the payee name Quicken shows) and 2 as
  `statement_name` (it matches the raw name the bank sends). Any other number
  is passed through as text, such as `"7"`.
- **Rules are read, never applied.** The server does not rename anything; the
  payee on a transaction is already the renamed one.

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{}
```

Result:

```json
[{"pattern": "SQ *CAFE LUNA", "renamed_to": "Café Luna",
  "original_statement_name": "SQ *CAFE LUNA 0042", "original_quicken_name": null,
  "rule_type": "statement_name", "last_used_date": null, "created_date": "2023-12-10"},
 {"pattern": "Wholefds Mkt", "renamed_to": "Whole Foods",
  "original_statement_name": null, "original_quicken_name": "Wholefds Mkt",
  "rule_type": "quicken_name", "last_used_date": "2024-01-31", "created_date": "2023-12-05"}]
```

</details>

### `list_quickfill_rules`

| Argument | Type | Meaning |
|---|---|---|
| `payee_search` | string | Text the rule's payee name must contain, ignoring case |
| `limit` | integer 1–500 | Maximum rows returned (default 50) |
| `offset` | integer, 0 or more | Rules to skip before the first row (default 0) |

The result is an object with `rules`, `total_rows` and `truncated`, like
`search_payees`. Rules are ordered by payee.

A file can hold more rules than one call returns. `truncated` is true while
more rules follow the page, so to read them all, call again with `offset`
raised by `limit` until it is false. `total_rows` is the same on every page.

A QuickFill rule is what Quicken fills in when a new transaction has a payee
it has seen before: the category, and sometimes an amount, a memo or a
transfer.

| Field | Meaning |
|---|---|
| `payee` | The payee the rule is for |
| `amount` | The amount the rule fills in; null when it sets none |
| `last_used_date` | When the rule was last used |
| `use_for_downloaded` | Whether the rule also applies to downloaded transactions |
| `locked` | True when Quicken will not change the rule from new transactions |
| `splits` | What the rule fills in, in order; usually one |

Each split has `category` (the full path, as in `list_categories`),
`transfer_account` (the other account, when the rule is a transfer), `amount`
and `memo`.

- **One payee can have several rules,** so there is one row per rule and not
  per payee.
- **Deleted rules are left out.** Quicken keeps the row of a rule you delete
  and marks it, so the file holds more rules than the Payees & Rules window
  shows. The tool lists and counts only the ones Quicken shows.
- **No amount is null.** Quicken stores an unset amount as 0, and the server
  reports it as null on rules and on splits.
- **A split with neither a category nor a transfer account** fills in nothing
  but the payee.
- **Rules are read, never applied.** They say what Quicken would fill in, not
  what any transaction holds; for that, use `query_transactions`.

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"payee_search": "whole"}
```

Result:

```json
{"total_rows": 2, "truncated": false,
 "rules": [
  {"payee": "Whole Foods", "amount": null, "last_used_date": "2024-02-01",
   "use_for_downloaded": true, "locked": false,
   "splits": [{"category": "Food & Dining > Groceries", "transfer_account": null,
               "amount": null, "memo": null}]},
  {"payee": "Whole Foods", "amount": -100.0, "last_used_date": "2024-01-15",
   "use_for_downloaded": false, "locked": true,
   "splits": [{"category": "Food & Dining > Groceries > Organic", "transfer_account": null,
               "amount": -80.0, "memo": null},
              {"category": "Food & Dining > Restaurants", "transfer_account": null,
               "amount": -20.0, "memo": "coffee beans"}]}]}
```

</details>

### `list_budgets`

No arguments. The result is an array with one row per budget, newest first:
`name`, `currency`, `first_month`, `last_month` and `category_count` (the
categories with a target in any month). Deleted budgets are left out.

Quicken budgets cover set months, often one calendar year. This tool shows
which months have one.

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{}
```

Result:

```json
[{"name": "2024 Budget", "currency": "USD", "first_month": "2024-01",
  "last_month": "2024-02", "category_count": 6},
 {"name": "2023 Budget", "currency": "USD", "first_month": "2023-12",
  "last_month": "2023-12", "category_count": 2}]
```

</details>

### `budget_vs_actual`

| Argument | Type | Meaning |
|---|---|---|
| `start_month`, `end_month` | `YYYY-MM`, required | Months to compare, inclusive; the same month twice for a single month |
| `budget` | string | Budget name, ignoring case. Omit to use the newest budget that covers these months. |
| `level` | integer 1–32 | Depth of the category tree to group at. 1 (default) is top-level categories. |
| `category` | string | Only categories whose path contains this: that category and everything beneath it |
| `account_types` | list of strings | Accounts to count spending in. Omit to count the accounts in Quicken's reports, as its budget window does. |
| `account_names` | list of strings | Accounts by exact name; overrides `account_types` |

The result is an object with `budget` (its name), `currency`, `start_month`,
`end_month`, `total`, `not_in_budget` and `categories`. Each category has `category`,
`category_path`, `target`, `actual`, `remaining` and `percent_used`, most over
budget first. `total` has `target`, `actual` and `remaining`.

- **Spending is positive here,** unlike in the other tools. `remaining` is
  `target` minus `actual`, so it is negative when you are over budget.
- **The figures follow Quicken's budget window.** Targets and actuals were
  compared with it for five months and a whole year, and agreed to the dollar.
- **Actual spending** is counted as in `spending_by_category`, refunds included,
  in the same accounts and in the budget's currency only. Income categories
  are left out.
- **Not in the budget.** Spending on a category that is not in the budget, nor
  beneath one that is, is left out of `total` and `categories`, as in Quicken.
  `not_in_budget` says how much there was.
- **No budget.** When no budget covers the months, `budget` is null and
  `categories` is empty. If a budget covers only some of them, only those are
  compared, and `start_month` and `end_month` say which.
- **Parent categories.** A target on a parent covers its whole branch. At
  deeper levels the parent keeps a row for what its subcategories do not
  account for, so rows never overlap and every level adds up to the same total.
  The parent's own target counts even when it is 0 or less than its
  subcategories add up to; its row then has a negative `target`. Their sum is
  used only when the parent has no target for the month.
- **No target.** A budgeted category without a target that month is listed with
  a `target` of 0 and a null `percent_used`.
- **The current month** compares a whole month's target with the spending so
  far.
- **Not included:** income targets, rollover from month to month, and accounts
  chosen for one budget only. If yours has such a choice, name the accounts.

<details>
<summary>Example call and result (invented data; a long result is cut to its first rows)</summary>

Arguments:

```json
{"start_month": "2024-01", "end_month": "2024-01", "level": 2}
```

Result:

```json
{"budget": "2024 Budget", "currency": "USD", "start_month": "2024-01", "end_month": "2024-01",
 "total": {"target": 335.0, "actual": 157.75, "remaining": 177.25},
 "not_in_budget": 0.0,
 "categories": [
  {"category": "Restaurants", "category_path": "Food & Dining > Restaurants",
   "target": 40.0, "actual": 65.5, "remaining": -25.5, "percent_used": 163.8},
  {"category": "(Uncategorized)", "category_path": "(Uncategorized)",
   "target": 10.0, "actual": 12.25, "remaining": -2.25, "percent_used": 122.5},
  {"category": "Consulting Costs", "category_path": "Consulting Costs",
   "target": 25.0, "actual": 0.0, "remaining": 25.0, "percent_used": 0.0}]}
```

</details>

## Error messages

A tool failure is a normal result with `isError: true` and a text that starts
with `Error:`. Messages never include the path of your Quicken file.

| Message | Meaning |
|---|---|
| `no Quicken file is configured` | Set `QUICKEN_DB_PATH` or pass `--db`. |
| `the configured Quicken file was not found` | The path does not exist. |
| `the configured Quicken file could not be opened` | SQLite could not open the file at all, for example for lack of permission. |
| `the Quicken data is locked` | Quicken is not running with this file open. Open it and ask again. |
| `Quicken is saving its data right now` | A read met a save in progress. The server waits up to 2 seconds first; ask again. |
| `unknown argument '…'. Valid arguments: …` | A misspelled or unsupported argument. It is rejected, because a filter that was silently dropped would return everything. |
| `'start_date' is required (YYYY-MM-DD)` | A required argument is missing. |
| `'…' must be a date in YYYY-MM-DD format, got '…'` | The date does not exist or is not written that way. |
| `'end_date' is before 'start_date'` | The range is backwards. |
| `'…' must be an integer` / `must be a number` | Not a number, out of range, or not finite (`nan`, `inf`). |
| `'limit' must be between 1 and …` / `'level' must be between 1 and 32` / `'offset' must be 0 or more` | Out of the allowed range. |
| `'…' must be one of: …` | Not one of the allowed words, such as `period` or `type`. |
| `<tool> failed: …` | An unexpected error. The details are on stderr. |

Protocol problems are JSON-RPC errors, not tool results:

| Code | When |
|---|---|
| `-32700` | The line is not valid JSON. |
| `-32600` | The message is not a request object, or has no string `method`. |
| `-32601` | The method is not one the server implements. |
| `-32602` | `tools/call` has no parameters, no tool name or an unknown tool. |

## Command line and environment variables

```
tp_quicken_mcp [--db <path>]
tp_quicken_mcp --version
```

`--version` on its own prints the name and version and exits.
`--db` names the Quicken file and wins over `QUICKEN_DB_PATH`. Any other
argument prints the usage line and exits with status 2.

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

The `outcome` is one of:

| Outcome | Meaning | Also logged |
|---|---|---|
| `ok` | The tool returned a result. | `result.bytes`, and `result.items` (rows returned) |
| `tool_error` | The tool answered with an `Error:` message. | `message` |
| `invalid_params` | The call was rejected before a tool ran. | `message` |

Arguments are logged as sent, so a payee or category you searched for does
appear in the log. Turn the log off with `TP_QUICKEN_MCP_AUDIT=0`. An invalid
`TP_QUICKEN_MCP_AUDIT` or a relative `TP_QUICKEN_MCP_AUDIT_FILE` stops the
server at startup with a message on stderr.

## Privacy and security

- **Read-only at the lowest level.** The database is opened with SQLite's
  read-only flag. There is no code path that opens the Quicken file for
  writing.
- **No free-form SQL.** Every tool runs one fixed query with bound parameters.
  Nothing a client sends becomes SQL text.
- **No network.** The server talks only over its own stdin and stdout.
- **The file's path stays private.** It is never included in a result or an
  error message, and the startup line on stderr says only "configured".
- **Results are not logged.** The audit log records sizes and row counts, never
  balances, payees or amounts. It is readable only by you (`0600`).
- **stdout carries protocol messages only.** Diagnostics go to stderr.
- **What leaves your Mac is up to the client.** Tool results go to the MCP
  client, which sends them to its AI model. That is outside this server's
  control.
- **Your configuration is not committed.** `config/mcp.json` is git-ignored,
  and the test data in `src/fixture.zig` is invented.

## How it works

```
MCP client ──stdin──▶ main.zig ──▶ mcp.zig ──▶ tools.zig ──▶ tools/<name>.zig
           ◀─stdout──     │           │             │               │
                          │      audit.zig     quicken_db.zig   one SQL query
                          │     (append line)  (open read-only)      │
                          └── stderr: logs            └──── sqlite.zig ─┘
```

- **Transport.** Newline-delimited JSON-RPC 2.0 over stdio. The server
  implements `initialize`, `ping`, `tools/list` and `tools/call`, and ignores
  notifications. It speaks MCP protocol versions `2025-11-25`, `2025-06-18`,
  `2025-03-26` and `2024-11-05`, answering with the client's version when it
  knows it.
- **One query per call.** Each tool is a single static SQL statement. SQLite
  builds the JSON result itself with `json_group_array(json_object(...))`, and
  list arguments are bound as JSON arrays read with `json_each(?)`.
- **The Quicken file.** A `.quicken` file is a folder. Inside it, `data` is a
  Core Data SQLite database while Quicken has the file open. When Quicken
  closes the file it replaces `data` with a small stub and keeps the real data
  encrypted. So on every call the server checks the file again: it reopens it
  when it was replaced or changed, and reports "locked" when the accounts table
  is missing.
- **Shared rules.** What counts as spending or income is defined once
  (`tools.counted_money`, `tools.is_spending`) and used by every tool that
  sums. The category tree is one recursive query (`tools.category_tree`).
- **Dates.** Quicken stores seconds since 2001-01-01 UTC and puts each
  transaction at 12:00 UTC, so reading dates in UTC gives the date Quicken
  shows.
- **SQLite binding.** `src/sqlite.zig` declares the 17 C functions it needs
  by hand. There are no headers, no translate-c step and no package.

## Limitations

- **Quicken must be running with the file open.** Otherwise there is nothing
  readable on disk.
- **macOS and Quicken for Mac only.** Quicken for Windows uses a different
  file format.
- **Quicken's schema is private.** It is not documented and can change with
  any Quicken release. Some meanings were inferred from a real file and are
  recorded as such in ADR 0001: category types, reconcile status values, and
  how transfers and scheduled transactions are marked. A query that names a
  column a different Quicken version lacks fails with `<tool> failed`.
- **No writes, and no free-form SQL tool.** Both are deliberate.
- **Uncategorized payments.** A card payment or transfer that Quicken did not
  mark as one, and that has no category, is counted: as spending when it
  leaves checking, and as `uncategorized_income` when it arrives there.
  Categorize it in Quicken to fix the figure.
- **Money in with no category on a credit card** is income in Quicken's report,
  but `cash_flow` leaves it out.
- **No currency conversion.** Rows in different currencies are never added.
- **Holdings are not balances.** `list_portfolio` is built from tax lots and
  stored quotes: no cash, no live prices, and shares times price may be wrong
  for bonds.
- **Reconcile status** reads any unknown value as `uncleared`.
- **Text search folds case for ASCII only.** `café` finds `Café`, but `CAFÉ`
  does not.
- **Empty periods have no row** in `cash_flow` and `spending_over_time`.
- **A row limit can cut a split transaction in two.** `totals` is still right.
- **Quicken's separate accounts, and investment accounts that track only
  holdings, are not counted** in sums unless you ask for them. `query_transactions` and `search_payees` do include them.

## Troubleshooting

| Symptom | What to do |
|---|---|
| The client does not list the server or its tools | Start a new session; a session opened before the install does not see it. For Claude Desktop, quit and reopen the app. In Claude Code, check `claude mcp list` and `/mcp`. |
| A tool is missing after an update | The client is still running the old process. Start a new session. |
| Every call says `the Quicken data is locked` | Open the file in Quicken. If it is open, check that `QUICKEN_DB_PATH` names that file and not a copy or a backup. |
| `no Quicken file is configured` | `QUICKEN_DB_PATH` is missing from the client's entry. Fix `config/mcp.json` and run the install step again. |
| `the configured Quicken file was not found` | The file was moved or renamed. Update the path and reinstall. |
| `Quicken is saving its data right now` | Ask again. It happens when a call lands during a save or a bank download. |
| A total looks too high | Look for a card payment or transfer with no category; see [Limitations](#limitations). `query_transactions` with the same dates shows the rows, with `is_transfer` on each. |
| A merchant filter finds nothing | Run `search_payees`; banks send several spellings of one merchant. |
| The build cannot find SQLite | `brew install sqlite`, or pass `-Dsqlite-prefix=…`. On Intel Macs the prefix is `/usr/local/opt/sqlite`. |
| An install step says `HOME is not set` | Run it from a normal shell, or register the binary by hand. |
| You want to see what the client asked | Read `~/.local/state/tp-quicken-mcp/audit.log`. |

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

## Development

| Task | Command |
|---|---|
| Build | `zig build -Doptimize=safe` |
| All tests | `zig build test --summary all` |
| One test by name | `zig test src/root.zig -lc /opt/homebrew/opt/sqlite/lib/libsqlite3.a --test-filter "<name>"` |
| Format | `zig fmt src tools build.zig` |
| Format check | `zig fmt --check src tools build.zig` |
| Full rebuild | `zig build clean` |

**Git hooks**

[prek](https://prek.j178.dev), a drop-in replacement for pre-commit, runs the
hooks in `.pre-commit-config.yaml`. Install them once per clone:

```sh
brew install prek gitleaks actionlint zizmor
prek install
```

| When | Hook | What it does |
|---|---|---|
| Commit | gitleaks | Scans the staged changes for secrets |
| Commit | `detect-private-key`, `forbid-env-files` | Refuse private keys and env files |
| Commit, push | `check-added-large-files` | Refuses new files over 512 KB |
| Commit | `check-merge-conflict` | Refuses conflict markers left over from a merge |
| Commit | `zig-fmt` | Runs `zig fmt --check` on staged Zig files |
| Push | gitleaks | Scans the whole history for secrets |
| Push | actionlint, zizmor | Check the GitHub Actions workflows for mistakes and security problems |

```sh
prek run                                     # commit hooks on what is staged
prek run --all-files                         # commit hooks on every tracked file
prek run --all-files --stage pre-push        # push hooks
```

The hooks only check; they never change your files. When `zig-fmt` stops a
commit, run `zig fmt src tools build.zig`, stage the result and commit again.
The tests are not a hook: run them yourself, and CI runs them again along with
the format check.

| Layer | Technology |
|-------|-----------|
| Language | Zig 0.17.1, standard library only |
| Database | SQLite 3.44 or newer, static `libsqlite3.a` from Homebrew, read-only |
| Protocol | MCP over stdio (JSON-RPC 2.0), written by hand |
| Tests | Zig's built-in test runner against an invented fixture database |

<details>
<summary>Project structure</summary>

```
tp-quicken-mcp/
├── .github/workflows/
│   ├── ci.yml                 format, test, build and smoke-test on macOS
│   └── release.yml            build and publish a release from a version tag
├── .pre-commit-config.yaml    git hooks (see Development)
├── build.zig                  build, test, install and client steps
├── build.zig.zon              package metadata and version
├── config/
│   ├── mcp.example.json       template for the client entry
│   └── mcp.json               your entry (git-ignored)
├── src/
│   ├── main.zig               stdio loop, --db and environment
│   ├── root.zig               library root
│   ├── mcp.zig                JSON-RPC and MCP methods
│   ├── tools.zig              tool registry, argument parsing, shared SQL
│   ├── tools/
│   │   ├── list_accounts.zig
│   │   ├── list_categories.zig
│   │   ├── query_transactions.zig
│   │   ├── search_payees.zig
│   │   ├── spending_by_category.zig
│   │   ├── spending_over_time.zig
│   │   ├── cash_flow.zig
│   │   ├── list_portfolio.zig
│   │   ├── list_renaming_rules.zig
│   │   ├── list_quickfill_rules.zig
│   │   ├── list_budgets.zig
│   │   └── budget_vs_actual.zig
│   ├── quicken_db.zig         finding, opening and re-checking the file
│   ├── sqlite.zig             hand-written SQLite binding
│   ├── dates.zig              dates and the Core Data epoch
│   ├── audit.zig              audit log
│   └── fixture.zig            invented test database
├── tools/
│   └── mcp_config.zig         edits client config files for the install steps
├── docs/adr/                  architecture decision records
├── CHANGELOG.md               changes in each version
├── CLAUDE.md                  guidance for AI coding assistants
├── THIRD_PARTY_NOTICES.md
├── llms.txt                   short project card for language models
└── llms-full.txt              longer reference for language models
```

</details>

**Adding a tool**

1. Create `src/tools/<name>.zig` with a `pub const tool: tools.Tool` (name,
   description, JSON input schema, handler) and its tests.
2. Register it in `tools.all` and in the test block at the end of
   `src/tools.zig`, and add its name to the `tools/list` test in `src/mcp.zig`
   and to the smoke test in `.github/workflows/ci.yml`.
3. Name every argument in the input schema; anything else is rejected before
   the handler runs.
4. If it sums money, use `tools.counted_money` and `tools.is_spending`, and
   group by `ZACCOUNT.ZCURRENCY`. If it rolls up or filters by category, start
   from `tools.category_tree`.
5. If it has a row limit, return an object with `total_rows` and `truncated`,
   and teach `audit.loggedResult` the name of its array.
6. Document it here, and record any new counting rule as an ADR amendment.

**Rules of the house**

- Write the failing test first.
- Test data is invented. Never commit real financial data, and never put a
  real file name in the repository.
- The version lives in `build.zig.zon` and in `mcp.server_version`; change
  both, or `zig build` fails. Then update the badge at the top of this file,
  `llms.txt` and `llms-full.txt`, which only CI checks.
- To release, give the version a section in `CHANGELOG.md`, wait for CI to pass
  on `main`, then push a tag such as `v0.8.0`. `release.yml` tests and builds
  that tag and publishes it. It stops if the tag, the version and the changelog
  do not agree.

## Roadmap

Done:

- [x] Accounts, categories and transactions
- [x] Category tree, totals past the row limit, refunds, strict arguments (0.2.0)
- [x] `cash_flow`; check number, reconcile status and transfer flag on rows (0.3.0)
- [x] `spending_over_time`, `search_payees` and `list_portfolio` (0.4.0)
- [x] Filters on reconcile status, check number and transfers (0.5.0)
- [x] `list_renaming_rules` and `list_quickfill_rules` (0.6.0)
- [x] `--version`; deleted rules and merged payees left out (0.7.0)
- [x] `list_budgets` and `budget_vs_actual` (0.8.0)
- [x] Balances as in Quicken's sidebar, and option values (0.9.0)
- [x] Gains on sales in `cash_flow` (0.10.0)
- [x] Separate accounts marked in `list_accounts` (0.11.0)
- [x] MIT license

Ideas, none of them promised:

- [ ] A snapshot to answer from while Quicken is closed
- [ ] The other account of a transfer
- [ ] A read-only SQL tool, guarded by SQLite itself and not by keyword checks
- [ ] Income targets and rollover in budgets
- [ ] Scheduled bills

## Contributing

Changes are welcome under the project's [MIT License](LICENSE). For any change:

- keep `zig build test --summary all` and `zig fmt --check src tools build.zig`
  passing;
- use only invented data in tests;
- write commit messages in the
  [Conventional Commits](https://www.conventionalcommits.org) form;
- record significant decisions in `docs/adr/`, and user-visible changes in
  [`CHANGELOG.md`](CHANGELOG.md).

## Design decisions

Recorded as ADRs in [`docs/adr/`](docs/adr/):

- [0001](docs/adr/0001-native-read-only-quicken-mcp-v1.md) covers the design
  and, in its amendments, every counting rule with the evidence for it.
- [0002](docs/adr/0002-audit-log-of-tool-calls.md) covers the audit log.

## Credits

- [dweekly/quicken-mac-mcp](https://github.com/dweekly/quicken-mac-mcp) (MIT),
  for the Quicken for Mac schema knowledge and the SQL that the tools port.
- [sgoley/quicken-mcp-server](https://github.com/sgoley/quicken-mcp-server),
  for the ideas of account balances and a free-text search.
- The SQLite wrapper, MCP layer, argument parsing, audit log and install steps
  come from the sibling projects tp-things3-mcp and tp-imap-mcp.

## Disclaimer

**Use this software at your own risk.** It is provided "as is", without warranty
of any kind, express or implied. Its figures may be wrong or incomplete: some of
what they rest on was inferred from how Quicken stores its data. Check them in
Quicken before you rely on them for taxes, budgets or any other financial
decision. The full terms are in the [MIT License](LICENSE).

## License

[MIT](LICENSE). Pawel Osiczko.

The SQL ported from dweekly/quicken-mac-mcp is used under the MIT License; its
notice is in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

# 2. Keep a local audit log of every tool call

- **Date:** 2026-12-07
- **Status:** Accepted

## Context

The sibling servers keep a record of every tool call (tp-imap-mcp ADR 0023,
tp-things3-mcp ADR 0002), because the MCP client's transcript belongs to the
client, can be summarized away, and does not exist for other clients. This
server only reads, but it reads financial data, and the user wants the same
answer to "what did the MCP look at, and when?".

Options considered:

- **No log.** Nothing changes Quicken, so there is nothing to undo. Rejected
  for parity with the siblings and to keep a record of access.
- **Log results too.** That would copy balances, payees and amounts into a
  second file. Rejected.
- **Log every tool call with its arguments and the result's size.** Chosen.
- **Log to stderr.** Shared with other diagnostics and often discarded by MCP
  clients. Rejected.

## Decision

- Every `tools/call` with a tool name, unknown tools included, appends one JSON
  line to `$XDG_STATE_HOME/tp-quicken-mcp/audit.log`, falling back to
  `$HOME/.local/state/tp-quicken-mcp/audit.log`. A relative
  `XDG_STATE_HOME` is ignored, per the XDG spec. The directory is created with
  mode `0700` and the file with `0600`. Other requests (`initialize`, `ping`,
  `tools/list`) are not logged.
- A line holds the UTC timestamp, tool, arguments, outcome (`ok` /
  `invalid_params` / `tool_error` with its message), duration in ms, and for
  `ok` the result as `{"bytes": n, "items": rows}`, never its content.
- Arguments are logged in full (payee and text searches, account names,
  amounts and dates) because the file is local and owner-only. Arrays over 10
  items become `{"count", "first"}`, and strings over 512 bytes are cut.
- The log rotates at 10 MB, keeping `audit.log.1` and `audit.log.2`.
- Writing is best effort. A log problem never fails a tool call, and the first
  failure is reported once on stderr.
- On by default. `TP_QUICKEN_MCP_AUDIT=0` (or `false`/`no`) turns it off, and
  `TP_QUICKEN_MCP_AUDIT_FILE` (an absolute path) moves it. The startup line on
  stderr shows the path or `off`.

## Consequences

- `grep` over one file shows every query the server answered and when.
- Search terms and account names are stored at rest, owner-only, bounded at
  about 30 MB.
- The format is JSON Lines, and the same as the siblings' apart from the
  `account` field, which only tp-imap-mcp has. Changes should add fields
  rather than rename them.

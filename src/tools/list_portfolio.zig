//! list_portfolio: open investment holdings with their cost basis and the
//! latest price Quicken has stored. SQL after dweekly/quicken-mac-mcp (MIT),
//! in the form its references/investments.md recommends: grouped by account
//! and security keys, with the latest quote chosen per security.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "list_portfolio",
    .description = "Investment holdings: one row per security per account, with `shares`, `cost_basis`, and the latest " ++
        "price Quicken has stored (`price`, `price_date`, `market_value`, `gain_loss`, `gain_loss_pct`). Prices " ++
        "are stored quotes, not live ones: always report `price_date`, and they are null when Quicken has no " ++
        "quote. `gain_loss` is null when `cost_basis` is 0, which means it was never recorded: say the cost is " ++
        "unknown. Negative `shares` are a short position. Holdings come from tax lots, so cash in an investment " ++
        "account is not listed, and the rows are not an account balance. `market_value` is shares times price, " ++
        "where an option's `shares` are those its contracts cover; it may be wrong for bonds. Each row carries " ++
        "its account's `currency`; never add rows in different currencies.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Only these accounts, by exact name"}
    \\}}
    ,
    .handler = run,
};

/// `priced`: every open holding with its latest stored quote. `list_accounts`
/// builds on it too, so that both give an account's holdings the same value.
pub const priced_cte =
    \\holdings AS (
    \\  SELECT a.Z_PK AS account_id, a.ZNAME AS account, a.ZCURRENCY AS currency,
    \\         sec.Z_PK AS security_id, sec.ZNAME AS security, sec.ZTICKER AS ticker,
    \\         -- An option's units are contracts; other securities store 0 here.
    \\         SUM(l.ZLATESTUNITS) * COALESCE(NULLIF(sec.ZSHARESPERCONTRACT, 0), 1) AS shares,
    \\         SUM(l.ZLATESTCOSTBASIS) AS cost_basis
    \\  FROM ZLOT l
    \\  JOIN ZPOSITION p ON l.ZPOSITION = p.Z_PK
    \\  JOIN ZSECURITY sec ON p.ZSECURITY = sec.Z_PK
    \\  JOIN ZACCOUNT a ON p.ZACCOUNT = a.Z_PK
    \\  -- A lot whose units round to nothing is closed. Negative units are kept:
    \\  -- a short position.
    \\  WHERE ABS(COALESCE(l.ZLATESTUNITS, 0)) > 0.000000001
    \\  -- By key, so that two accounts or securities with one name stay apart.
    \\  GROUP BY a.Z_PK, sec.Z_PK
    \\), priced AS (
    \\  SELECT h.*, q.ZCLOSINGPRICE AS price, q.ZQUOTEDATE AS quote_ts
    \\  FROM holdings h
    \\  LEFT JOIN ZSECURITYQUOTE q ON q.Z_PK = (
    \\    SELECT q2.Z_PK FROM ZSECURITYQUOTE q2 WHERE q2.ZSECURITY = h.security_id
    \\    ORDER BY q2.ZQUOTEDATE DESC, q2.Z_PK DESC LIMIT 1)
    \\)
;

const sql = "WITH " ++ priced_cte ++
    \\
    \\SELECT json_group_array(json_object(
    \\  'account', account,
    \\  'security', security,
    \\  'ticker', ticker,
    \\  'currency', currency,
    \\  'shares', ROUND(shares, 6),
    \\  'cost_basis', ROUND(cost_basis, 2),
    \\  'price', price,
    \\  'price_date', date(quote_ts + 978307200, 'unixepoch'),
    \\  'market_value', ROUND(shares * price, 2),
    \\  -- A zero cost basis usually means it was never recorded, not that the
    \\  -- holding was free, so no gain is claimed without one.
    \\  'gain_loss', CASE WHEN cost_basis <> 0 THEN ROUND(shares * price - cost_basis, 2) END,
    \\  'gain_loss_pct', CASE WHEN cost_basis <> 0 THEN ROUND((shares * price - cost_basis) * 100.0 / ABS(cost_basis), 2) END
    \\) ORDER BY account, security, account_id, security_id)
    \\FROM priced
    \\WHERE ?1 IS NULL OR account IN (SELECT value FROM json_each(?1))
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const account_names = try args.jsonList("account_names");
    return tools.queryJson(conn, arena, sql, &.{if (account_names) |n| .{ .text = n } else .null});
}

test "lists open holdings with the latest stored price" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_portfolio", "{}");
    // Sold Out Corp has no units left and is not listed.
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try tools.expectField(rows[0], "account", "Brokerage");
    try tools.expectField(rows[0], "security", "Acme Index Fund");
    try tools.expectField(rows[0], "ticker", "ACMEX");
    try tools.expectField(rows[0], "currency", "USD");
    // Two open lots; the sold lot adds nothing.
    try tools.expectField(rows[0], "shares", 15.0);
    try tools.expectField(rows[0], "cost_basis", 1600.0);
    // The newer of two quotes.
    try tools.expectField(rows[0], "price", 120.0);
    try tools.expectField(rows[0], "price_date", "2024-02-01");
    try tools.expectField(rows[0], "market_value", 1800.0);
    try tools.expectField(rows[0], "gain_loss", 200.0);
    try tools.expectField(rows[0], "gain_loss_pct", 12.5);
}

test "a holding with no quote or no cost basis has nulls, not zeros" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_portfolio", "{}");
    try tools.expectField(rows[1], "security", "Private Bond");
    try tools.expectField(rows[1], "ticker", null);
    try tools.expectField(rows[1], "shares", 2.0);
    try tools.expectField(rows[1], "price", null);
    try tools.expectField(rows[1], "price_date", null);
    try tools.expectField(rows[1], "market_value", null);
    try tools.expectField(rows[1], "gain_loss", null);
    try tools.expectField(rows[1], "gain_loss_pct", null);
}

test "filters by account name" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 2), (try t.rows("list_portfolio", "{\"account_names\":[\"Brokerage\"]}")).len);
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("list_portfolio", "{\"account_names\":[\"Everyday Checking\"]}")).len);
}

test "an option counts the shares in its contracts, and a short position has a gain" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try t.change(
        \\INSERT INTO ZSECURITY VALUES (900, 'CALL ACME $50', 'ACME C50', 100), (901, 'CALL ACME $55', 'ACME C55', 100);
        \\INSERT INTO ZPOSITION VALUES (900, 5, 900), (901, 5, 901);
        \\INSERT INTO ZLOT (Z_PK, ZPOSITION, ZLATESTUNITS, ZLATESTCOSTBASIS) VALUES (900, 900, 2, 800.0), (901, 901, -1, -300.0);
        \\INSERT INTO ZSECURITYQUOTE VALUES (900, 900, 728438400, 5.0), (901, 901, 728438400, 2.4);
    );
    const rows = try t.rows("list_portfolio", "{}");
    try tools.expectField(rows[1], "security", "CALL ACME $50");
    try tools.expectField(rows[1], "shares", 200.0);
    try tools.expectField(rows[1], "market_value", 1000.0);
    try tools.expectField(rows[1], "gain_loss", 200.0);
    try tools.expectField(rows[1], "gain_loss_pct", 25.0);
    // Sold for 300 and worth 240 to buy back: 60 ahead, 20% of what it brought in.
    try tools.expectField(rows[2], "shares", -100.0);
    try tools.expectField(rows[2], "market_value", -240.0);
    try tools.expectField(rows[2], "gain_loss", 60.0);
    try tools.expectField(rows[2], "gain_loss_pct", 20.0);
}

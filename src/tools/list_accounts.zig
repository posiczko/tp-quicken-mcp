//! list_accounts: every account, with its balance in Quicken and the balance
//! the bank last reported. The first is worked out from transactions and
//! holdings, as in Quicken's sidebar (ADR 0001); the second is null for
//! accounts not connected to a bank.

const std = @import("std");
const tools = @import("../tools.zig");
const list_portfolio = @import("list_portfolio.zig");

pub const tool: tools.Tool = .{
    .name = "list_accounts",
    .description = "List Quicken accounts with name, type, currency, active/closed status and two balances. `balance` is " ++
        "the account's balance in Quicken today, as its sidebar shows it: use this one. For an investment account " ++
        "it is cash plus holdings at their latest stored prices, and it is null when a holding has no price. Debts " ++
        "are negative. `institution_balance` is what the bank last reported, on `balance_as_of`; it can be old, " ++
        "leaves out an investment account's holdings, and is null for accounts not connected to a bank. For net " ++
        "worth or any other total, add up `balance` but leave out accounts where `separate` is true, as Quicken " ++
        "does, and say which you left out; include them only if asked. Never add balances in different " ++
        "currencies. Optionally filter by account type.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"account_type":{"type":"string","description":"Account type, case-insensitive: CHECKING, SAVINGS, CREDITCARD, INVESTMENT, ..."}
    \\}}
    ,
    .handler = run,
};

const sql = "WITH " ++ list_portfolio.priced_cte ++
    \\, held AS (
    \\  -- Quicken rounds each holding before adding them up. SUM skips a holding
    \\  -- with no price, so those are counted.
    \\  SELECT account_id, SUM(ROUND(shares * price, 2)) AS value, SUM(price IS NULL) AS unpriced
    \\  FROM priced GROUP BY account_id
    \\), recorded AS (
    \\  SELECT t.ZACCOUNT AS account_id, SUM(t.ZAMOUNT) AS total
    \\  FROM ZTRANSACTION t
    \\  WHERE t.Z_ENT IS NOT (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'SmartCashFlowTransaction')
    \\    AND date(COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) + 978307200, 'unixepoch') <= date('now', 'localtime')
    \\  GROUP BY t.ZACCOUNT
    \\)
    \\SELECT json_group_array(json_object(
    \\  'id', a.Z_PK,
    \\  'name', a.ZNAME,
    \\  'type', a.ZTYPENAME,
    \\  'currency', a.ZCURRENCY,
    \\  'active', json(CASE WHEN a.ZACTIVE = 1 THEN 'true' ELSE 'false' END),
    \\  'closed', json(CASE WHEN a.ZCLOSED = 1 THEN 'true' ELSE 'false' END),
    \\  'separate', json(CASE WHEN COALESCE(a.ZUSEDINREPORTS, 1) = 0 THEN 'true' ELSE 'false' END),
    \\  'balance', CASE WHEN COALESCE(held.unpriced, 0) = 0
    \\    THEN ROUND(COALESCE(recorded.total, 0.0) + COALESCE(held.value, 0.0), 2) END,
    \\  'institution_balance', ROUND(a.ZONLINEBANKINGLEDGERBALANCEAMOUNT, 2),
    \\  'balance_as_of', date(a.ZONLINEBANKINGLEDGERBALANCEDATE + 978307200, 'unixepoch')
    \\) ORDER BY a.ZNAME, a.Z_PK)
    \\FROM ZACCOUNT a
    \\LEFT JOIN recorded ON recorded.account_id = a.Z_PK
    \\LEFT JOIN held ON held.account_id = a.Z_PK
    \\WHERE ?1 IS NULL OR UPPER(a.ZTYPENAME) = UPPER(?1)
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const account_type = try args.string("account_type");
    return tools.queryJson(conn, arena, sql, &.{if (account_type) |t| .{ .text = t } else .null});
}

test "lists accounts with institution balances" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_accounts", "{}");
    try std.testing.expectEqual(@as(usize, 5), rows.len);
    try tools.expectField(rows[0], "name", "Brokerage");
    try tools.expectField(rows[1], "name", "Everyday Checking");
    try tools.expectField(rows[1], "active", true);
    try tools.expectField(rows[1], "closed", false);
    try tools.expectField(rows[1], "balance", 2318.0);
    try tools.expectField(rows[1], "institution_balance", 1234.56);
    try tools.expectField(rows[1], "balance_as_of", "2024-01-31");
    try tools.expectField(rows[1], "currency", "USD");
    try tools.expectField(rows[2], "name", "Old Savings");
    try tools.expectField(rows[2], "closed", true);
    try tools.expectField(rows[3], "institution_balance", null);
    try tools.expectField(rows[3], "balance_as_of", null);
    try tools.expectField(rows[4], "name", "Travel Card");
    try tools.expectField(rows[4], "currency", "EUR");
}

test "filters by account type, ignoring case" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_accounts", "{\"account_type\":\"creditCard\"}");
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try tools.expectField(rows[0], "name", "Rewards Card");
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("list_accounts", "{\"account_type\":\"brokerage\"}")).len);
}

/// The balance in `list_accounts` of the account with this name.
fn balanceOf(t: *tools.TestRun, name: []const u8) !std.json.Value {
    for (try t.rows("list_accounts", "{}")) |row| {
        if (std.mem.eql(u8, row.object.get("name").?.string, name)) return row.object.get("balance").?;
    }
    return error.NoSuchAccount;
}

test "balance is the sum of the account's transactions up to today, without scheduled ones" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try t.change(
        \\INSERT INTO ZACCOUNT (Z_PK, Z_ENT, ZACTIVE, ZCLOSED, ZNAME, ZTYPENAME, ZCURRENCY, ZUSEDINREPORTS)
        \\  VALUES (900, 1, 1, 0, 'New Checking', 'CHECKING', 'USD', 1), (901, 1, 1, 0, 'Empty', 'CHECKING', 'USD', 1);
        \\INSERT INTO ZTRANSACTION (Z_PK, Z_ENT, ZACCOUNT, ZENTEREDDATE, ZPOSTEDDATE, ZAMOUNT, ZEXCLUDEFROMREPORTS) VALUES
        \\  (900, 80, 900, 726969600, 726969600, 100.0, 0),
        \\  (901, 80, 900, 726969600, NULL, -30.25, 1),
        \\  -- In 2100.
        \\  (902, 80, 900, 3124267200, 3124267200, -7.0, 0);
        \\INSERT INTO ZTRANSACTION (Z_PK, Z_ENT, ZACCOUNT, ZENTEREDDATE, ZAMOUNT) VALUES
        \\  (903, (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'SmartCashFlowTransaction'), 900, 726969600, -900.0);
    );
    try std.testing.expectApproxEqAbs(@as(f64, 69.75), (try balanceOf(t, "New Checking")).float, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f64, 0), (try balanceOf(t, "Empty")).float, 0.0001);
}

test "an investment account's balance is its cash and its holdings" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    // One holding has no price, so the account's value is not known.
    try std.testing.expectEqual(std.json.Value.null, try balanceOf(t, "Brokerage"));
    try t.change(
        \\INSERT INTO ZSECURITYQUOTE VALUES (900, 31, 728438400, 50.0);
        \\INSERT INTO ZTRANSACTION (Z_PK, Z_ENT, ZACCOUNT, ZENTEREDDATE, ZAMOUNT) VALUES (900, 80, 5, 726969600, 25.5);
    );
    // 15 x 120 + 2 x 50 in holdings and 25.50 in cash.
    try std.testing.expectApproxEqAbs(@as(f64, 1925.5), (try balanceOf(t, "Brokerage")).float, 0.0001);
}

test "marks the accounts Quicken keeps apart from its totals" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try t.change("UPDATE ZACCOUNT SET ZUSEDINREPORTS = 0 WHERE ZNAME = 'Old Savings'; " ++
        "UPDATE ZACCOUNT SET ZUSEDINREPORTS = NULL WHERE ZNAME = 'Travel Card';");
    for (try t.rows("list_accounts", "{}")) |row| {
        const apart = std.mem.eql(u8, row.object.get("name").?.string, "Old Savings");
        try tools.expectField(row, "separate", apart);
    }
}

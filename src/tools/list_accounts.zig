//! list_accounts: every account, with the balance the bank last reported.
//! The balance is never derived from transaction sums (see dweekly's
//! references/balances.md): manual accounts get null.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "list_accounts",
    .description = "List Quicken accounts with name, type, currency, active/closed status, and the institution-reported " ++
        "balance with its as-of date (null for accounts not connected to a bank). Optionally filter by account type.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"account_type":{"type":"string","description":"Account type, case-insensitive: CHECKING, SAVINGS, CREDITCARD, INVESTMENT, ..."}
    \\}}
    ,
    .handler = run,
};

const sql =
    \\SELECT json_group_array(json_object(
    \\  'id', a.Z_PK,
    \\  'name', a.ZNAME,
    \\  'type', a.ZTYPENAME,
    \\  'currency', a.ZCURRENCY,
    \\  'active', json(CASE WHEN a.ZACTIVE = 1 THEN 'true' ELSE 'false' END),
    \\  'closed', json(CASE WHEN a.ZCLOSED = 1 THEN 'true' ELSE 'false' END),
    \\  'institution_balance', ROUND(a.ZONLINEBANKINGLEDGERBALANCEAMOUNT, 2),
    \\  'balance_as_of', date(a.ZONLINEBANKINGLEDGERBALANCEDATE + 978307200, 'unixepoch')
    \\) ORDER BY a.ZNAME, a.Z_PK)
    \\FROM ZACCOUNT a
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

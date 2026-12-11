//! search_payees: payees whose name contains some text, with how often and
//! how recently each was used. After dweekly/quicken-mac-mcp (MIT); the last
//! date, the total count and the scheduled-transaction exclusion were added
//! here.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "search_payees",
    .description = "Find payees whose name contains `query`, ignoring case, most used first. Use it to learn how a " ++
        "merchant is spelled before filtering query_transactions by `payee_search`. Returns an object: `payees` " ++
        "(at most `limit` rows, each with `payee`, `transaction_count` and `last_transaction_date`), `total_rows` " ++
        "(how many payees matched in all) and `truncated`. Scheduled transactions are not counted, and payees " ++
        "merged away or deleted in Quicken are left out.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"query":{"type":"string","description":"Text the payee name must contain"},
    \\"limit":{"type":"integer","minimum":1,"maximum":500,"description":"Maximum rows (default 50)"}
    \\},"required":["query"]}
    ,
    .handler = run,
};

const sql =
    \\WITH matched AS (
    \\  SELECT p.Z_PK AS pk, p.ZNAME AS payee, COUNT(t.Z_PK) AS n,
    \\         MAX(COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE)) AS last_ts
    \\  FROM ZUSERPAYEE p
    \\  LEFT JOIN ZTRANSACTION t ON t.ZUSERPAYEE = p.Z_PK
    \\    -- Scheduled reminders share ZTRANSACTION but have not happened.
    \\    AND t.Z_ENT IS NOT (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'SmartCashFlowTransaction')
    \\  WHERE instr(lower(p.ZNAME), lower(?1)) > 0
    \\  GROUP BY p.Z_PK
    \\  -- Quicken keeps the row of a payee that was merged away or deleted and
    \\  -- raises its deletion count. One that still had transactions would stay.
    \\  HAVING COALESCE(p.ZDELETIONCOUNT, 0) = 0 OR COUNT(t.Z_PK) > 0
    \\), page AS (
    \\  SELECT * FROM matched ORDER BY n DESC, payee, pk LIMIT ?2
    \\)
    \\SELECT json_object(
    \\  'total_rows', (SELECT COUNT(*) FROM matched),
    \\  'truncated', json(CASE WHEN (SELECT COUNT(*) FROM matched) > ?2 THEN 'true' ELSE 'false' END),
    \\  'payees', json((SELECT json_group_array(json_object(
    \\    'payee', payee,
    \\    'transaction_count', n,
    \\    'last_transaction_date', date(last_ts + 978307200, 'unixepoch')
    \\  ) ORDER BY n DESC, payee, pk) FROM page))
    \\)
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const query = try args.string("query") orelse return args.fail("'query' is required", .{});
    const limit = try args.int("limit", 50);
    if (limit < 1 or limit > 500) return args.fail("'limit' must be between 1 and 500, got {d}", .{limit});
    return tools.queryJson(conn, arena, sql, &.{ .{ .text = query }, .{ .int = limit } });
}

fn search(t: *tools.TestRun, arguments: []const u8) !std.json.ObjectMap {
    const result, const body = try t.invoke("search_payees", arguments);
    if (result != .ok) return error.TestUnexpectedResult;
    return (try std.json.parseFromSliceLeaky(std.json.Value, t.arena_state.allocator(), body, .{})).object;
}

test "finds payees by part of the name, with their use" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const found = try search(t, "{\"query\":\"FOODS\"}");
    const payees = found.get("payees").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), payees.len);
    try tools.expectField(payees[0], "payee", "Whole Foods");
    // Four real transactions; the scheduled reminder is not one.
    try tools.expectField(payees[0], "transaction_count", 4);
    try tools.expectField(payees[0], "last_transaction_date", "2024-02-01");
    try std.testing.expectEqual(@as(i64, 1), found.get("total_rows").?.integer);
    try std.testing.expect(!found.get("truncated").?.bool);
}

test "most used first, and the limit never hides how many matched" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const found = try search(t, "{\"query\":\"o\",\"limit\":2}");
    const payees = found.get("payees").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), payees.len);
    try tools.expectField(payees[0], "payee", "Whole Foods");
    // Ties are broken by name.
    try tools.expectField(payees[1], "payee", "ACME Corp");
    try std.testing.expectEqual(@as(i64, 4), found.get("total_rows").?.integer);
    try std.testing.expect(found.get("truncated").?.bool);

    const none = try search(t, "{\"query\":\"zzz\"}");
    try std.testing.expectEqual(@as(usize, 0), none.get("payees").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 0), none.get("total_rows").?.integer);
}

test "a payee merged away or deleted in Quicken is not listed or counted" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const found = try search(t, "{\"query\":\"whole\"}");
    const payees = found.get("payees").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), payees.len);
    try tools.expectField(payees[0], "payee", "Whole Foods");
    try std.testing.expectEqual(@as(i64, 1), found.get("total_rows").?.integer);
    // A payee with no deletion count at all is still listed.
    const card = try search(t, "{\"query\":\"card services\"}");
    try std.testing.expectEqual(@as(usize, 1), card.get("payees").?.array.items.len);
}

test "query is required and limit is validated" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const r1, const m1 = try t.invoke("search_payees", "{}");
    try std.testing.expectEqual(tools.Result.failed, r1);
    try std.testing.expectEqualStrings("Error: 'query' is required", m1);
    const r2, const m2 = try t.invoke("search_payees", "{\"query\":\"a\",\"limit\":501}");
    try std.testing.expectEqual(tools.Result.failed, r2);
    try std.testing.expectEqualStrings("Error: 'limit' must be between 1 and 500, got 501", m2);
}

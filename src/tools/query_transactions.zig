//! query_transactions: transactions with filters, one row per split.
//! SQL ported from dweekly/quicken-mac-mcp (MIT), with a `text` filter over
//! payee and notes (from sgoley/quicken-mcp-server's search_transactions).

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "query_transactions",
    .description = "Query Quicken transactions, newest first. Returns one row per split, so a split transaction " ++
        "appears once per category, with `note` (whole transaction) and `split_note` (that split). " ++
        "Amounts are negative for money out. Dates are inclusive and use the posted date, or the entered date when there is none. " ++
        "Text filters match anywhere in the field, ignoring case. Scheduled transactions are left out, and each row " ++
        "carries its account's currency.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"start_date":{"type":"string","description":"On or after this date, YYYY-MM-DD"},
    \\"end_date":{"type":"string","description":"On or before this date, YYYY-MM-DD"},
    \\"account_types":{"type":"array","items":{"type":"string"},"description":"Only these account types, e.g. [\"CHECKING\",\"CREDITCARD\"]"},
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Only these accounts, by exact name"},
    \\"min_amount":{"type":"number","description":"Split amount at least this (e.g. -100 for outflows of 100 or less)"},
    \\"max_amount":{"type":"number","description":"Split amount at most this (e.g. -100 for outflows of 100 or more)"},
    \\"payee_search":{"type":"string","description":"Payee name contains this"},
    \\"category":{"type":"string","description":"Category or parent category name contains this"},
    \\"text":{"type":"string","description":"Payee, note or split note contains this"},
    \\"limit":{"type":"integer","minimum":1,"maximum":1000,"description":"Maximum rows (default 100)"}
    \\}}
    ,
    .handler = run,
};

const sql =
    \\WITH matched AS (
    \\  SELECT t.Z_PK AS transaction_id, s.Z_PK AS split_id,
    \\    COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) AS ts,
    \\    a.ZNAME AS account_name, a.ZTYPENAME AS account_type, a.ZCURRENCY AS currency,
    \\    p.ZNAME AS payee,
    \\    cat.ZNAME AS category, parent_cat.ZNAME AS parent_category,
    \\    s.ZAMOUNT AS amount, t.ZNOTE AS note, s.ZNOTE AS split_note
    \\  FROM ZTRANSACTION t
    \\  JOIN ZACCOUNT a ON t.ZACCOUNT = a.Z_PK
    \\  LEFT JOIN ZUSERPAYEE p ON t.ZUSERPAYEE = p.Z_PK
    \\  LEFT JOIN ZCASHFLOWTRANSACTIONENTRY s ON s.ZPARENT = t.Z_PK
    \\  LEFT JOIN ZTAG cat ON s.ZCATEGORYTAG = cat.Z_PK
    \\    AND cat.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  LEFT JOIN ZTAG parent_cat ON cat.ZPARENTCATEGORY = parent_cat.Z_PK
    \\  -- Scheduled reminders share ZTRANSACTION but have not happened.
    \\  WHERE t.Z_ENT IS NOT (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'SmartCashFlowTransaction')
    \\    AND (?1 IS NULL OR COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) >= ?1)
    \\    AND (?2 IS NULL OR COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) < ?2)
    \\    AND (?3 IS NULL OR UPPER(a.ZTYPENAME) IN (SELECT UPPER(value) FROM json_each(?3)))
    \\    AND (?4 IS NULL OR a.ZNAME IN (SELECT value FROM json_each(?4)))
    \\    AND (?5 IS NULL OR s.ZAMOUNT >= ?5)
    \\    AND (?6 IS NULL OR s.ZAMOUNT <= ?6)
    \\    AND (?7 IS NULL OR instr(lower(p.ZNAME), lower(?7)) > 0)
    \\    AND (?8 IS NULL OR instr(lower(cat.ZNAME), lower(?8)) > 0
    \\                    OR instr(lower(parent_cat.ZNAME), lower(?8)) > 0)
    \\    AND (?9 IS NULL OR instr(lower(p.ZNAME), lower(?9)) > 0
    \\                    OR instr(lower(t.ZNOTE), lower(?9)) > 0
    \\                    OR instr(lower(s.ZNOTE), lower(?9)) > 0)
    \\  ORDER BY ts DESC, transaction_id DESC, split_id
    \\  LIMIT ?10
    \\)
    \\SELECT json_group_array(json_object(
    \\  'transaction_id', transaction_id,
    \\  'posted_date', date(ts + 978307200, 'unixepoch'),
    \\  'account_name', account_name,
    \\  'account_type', account_type,
    \\  'currency', currency,
    \\  'payee', payee,
    \\  'category', category,
    \\  'parent_category', parent_category,
    \\  'amount', ROUND(amount, 2),
    \\  'note', note,
    \\  'split_note', split_note
    \\) ORDER BY ts DESC, transaction_id DESC, split_id)
    \\FROM matched
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const start = try args.date("start_date");
    const end = try args.date("end_date");
    const limit = try args.int("limit", 100);
    if (limit < 1 or limit > 1000) return args.fail("'limit' must be between 1 and 1000, got {d}", .{limit});

    return tools.queryJson(conn, arena, sql, &.{
        if (start) |d| .{ .int = d.startOfDay() } else .null,
        if (end) |d| .{ .int = d.endOfDayExclusive() } else .null,
        text(try args.jsonList("account_types")),
        text(try args.jsonList("account_names")),
        if (try args.number("min_amount")) |v| .{ .float = v } else .null,
        if (try args.number("max_amount")) |v| .{ .float = v } else .null,
        text(try args.string("payee_search")),
        text(try args.string("category")),
        text(try args.string("text")),
        .{ .int = limit },
    });
}

fn text(v: ?[]const u8) @import("../sqlite.zig").Param {
    return if (v) |s| .{ .text = s } else .null;
}

fn transactionIds(rows: []const std.json.Value, buf: []i64) []const i64 {
    for (rows, 0..) |row, i| buf[i] = row.object.get("transaction_id").?.integer;
    return buf[0..rows.len];
}

test "returns one row per split, newest first" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("query_transactions", "{}");
    var buf: [16]i64 = undefined;
    try std.testing.expectEqualSlices(i64, &.{ 106, 101, 105, 104, 103, 102, 100, 100, 108, 110, 109 }, transactionIds(rows, &buf));
    try tools.expectField(rows[0], "currency", "USD");
    try tools.expectField(rows[8], "currency", "EUR");
    try tools.expectField(rows[6], "category", "Groceries");
    try tools.expectField(rows[6], "parent_category", "Food & Dining");
    try tools.expectField(rows[6], "note", "weekly shop");
    try tools.expectField(rows[7], "split_note", "coffee beans");
    try tools.expectField(rows[7], "amount", -20.0);
}

test "scheduled transactions are left out" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("query_transactions", "{\"text\":\"rent reminder\"}")).len);
}

test "dates are inclusive and fall back to the entered date" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("query_transactions", "{\"start_date\":\"2024-01-20\",\"end_date\":\"2024-01-31\"}");
    var buf: [16]i64 = undefined;
    // 101 is at 23:00 on the end date; 106 is the next midnight.
    try std.testing.expectEqualSlices(i64, &.{ 101, 105, 104, 103 }, transactionIds(rows, &buf));
    try tools.expectField(rows[2], "posted_date", "2024-01-20");
}

test "filters by account, amount, payee, category and text" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    var buf: [16]i64 = undefined;
    try std.testing.expectEqualSlices(i64, &.{ 101, 104 }, transactionIds(try t.rows("query_transactions", "{\"account_names\":[\"Rewards Card\"]}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 101, 104, 108 }, transactionIds(try t.rows("query_transactions", "{\"account_types\":\"creditcard\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 106, 101, 103, 100, 109 }, transactionIds(try t.rows("query_transactions", "{\"max_amount\":-45.5}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{102}, transactionIds(try t.rows("query_transactions", "{\"min_amount\":\"0\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 101, 105 }, transactionIds(try t.rows("query_transactions", "{\"payee_search\":\"LUNA\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 106, 101, 105, 100, 100, 108 }, transactionIds(try t.rows("query_transactions", "{\"category\":\"food\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{100}, transactionIds(try t.rows("query_transactions", "{\"text\":\"Coffee\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 100, 100 }, transactionIds(try t.rows("query_transactions", "{\"text\":\"weekly\"}"), &buf));
}

test "non-ASCII search text matches as written; case folding is ASCII-only" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    var buf: [16]i64 = undefined;
    try std.testing.expectEqualSlices(i64, &.{ 101, 105 }, transactionIds(try t.rows("query_transactions", "{\"payee_search\":\"café\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 101, 105 }, transactionIds(try t.rows("query_transactions", "{\"payee_search\":\"CAFé\"}"), &buf));
    // SQLite's lower() folds ASCII only, so "É" does not match "é".
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("query_transactions", "{\"payee_search\":\"CAFÉ\"}")).len);
}

test "search text is literal, not a LIKE pattern" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("query_transactions", "{\"payee_search\":\"%\"}")).len);
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("query_transactions", "{\"text\":\"_\"}")).len);
}

test "limit is applied and validated" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 2), (try t.rows("query_transactions", "{\"limit\":\"2\"}")).len);
    const result, const message = try t.invoke("query_transactions", "{\"limit\":0}");
    try std.testing.expectEqual(tools.Result.failed, result);
    try std.testing.expectEqualStrings("Error: 'limit' must be between 1 and 1000, got 0", message);
}

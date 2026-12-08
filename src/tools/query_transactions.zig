//! query_transactions: transactions with filters, one row per split, with
//! the count and sum of every match so a row limit cannot hide the total.
//! SQL ported from dweekly/quicken-mac-mcp (MIT), with a `text` filter over
//! payee and notes (from sgoley/quicken-mcp-server's search_transactions).

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "query_transactions",
    .description = "Query Quicken transactions, newest first. Returns an object: `transactions` (at most `limit` rows), " ++
        "`total_rows` (how many matched in all), `truncated` (true when rows were cut off by `limit`) and `totals` " ++
        "(the summed amount, row count and transaction count of ALL matching rows, per currency). Use `totals` " ++
        "for sums instead of adding up rows, which may be truncated. There is one row per split, so a split transaction " ++
        "appears once per category, with `note` (whole transaction) and `split_note` (that split). " ++
        "Amounts are negative for money out. Dates are inclusive and use the posted date, or the entered date when there is none. " ++
        "Text filters match anywhere in the field, ignoring case. `category` matches a category and everything beneath it. " ++
        "Scheduled transactions are left out, and each row carries its account's currency and its `category_path`. " ++
        "`is_transfer` is true for a move between the user's own accounts, which is neither spending nor income; " ++
        "`reconcile_status` is reconciled, cleared or uncleared; `check_number` is null when there is none. " ++
        "All three can be filtered on; the `check_number` filter is an exact match.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"start_date":{"type":"string","description":"On or after this date, YYYY-MM-DD"},
    \\"end_date":{"type":"string","description":"On or before this date, YYYY-MM-DD"},
    \\"account_types":{"type":"array","items":{"type":"string"},"description":"Only these account types, e.g. [\"CHECKING\",\"CREDITCARD\"]"},
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Only these accounts, by exact name"},
    \\"min_amount":{"type":"number","description":"Split amount at least this (e.g. -100 for outflows of 100 or less)"},
    \\"max_amount":{"type":"number","description":"Split amount at most this (e.g. -100 for outflows of 100 or more)"},
    \\"payee_search":{"type":"string","description":"Payee name contains this"},
    \\"category":{"type":"string","description":"Category path contains this, e.g. \"Groceries\": that category and everything beneath it"},
    \\"text":{"type":"string","description":"Payee, note or split note contains this"},
    \\"reconcile_status":{"type":"array","items":{"type":"string","enum":["reconciled","cleared","uncleared"]},"description":"Only rows with one of these statuses, e.g. [\"cleared\",\"uncleared\"] for everything not yet reconciled"},
    \\"check_number":{"type":"string","description":"Only the transaction with exactly this check number"},
    \\"is_transfer":{"type":"boolean","description":"true for only transfers between the user's own accounts, false to leave them out"},
    \\"limit":{"type":"integer","minimum":1,"maximum":1000,"description":"Maximum rows (default 100)"}
    \\}}
    ,
    .handler = run,
};

/// Read off a real file: only status 2 rows belong to a reconciliation, and
/// freshly downloaded rows are 1.
const reconcile_status = "CASE t.ZRECONCILESTATUS WHEN 2 THEN 'reconciled' WHEN 1 THEN 'cleared' ELSE 'uncleared' END";
const is_transfer = "(t.ZTARGETACCOUNT IS NOT NULL OR t.ZSENDACCOUNT IS NOT NULL OR NULLIF(TRIM(s.ZTRANSFER), '') IS NOT NULL)";

const sql = "WITH RECURSIVE " ++ tools.category_tree ++
    \\, matched AS (
    \\  SELECT t.Z_PK AS transaction_id, s.Z_PK AS split_id,
    \\    COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) AS ts,
    \\    a.ZNAME AS account_name, a.ZTYPENAME AS account_type, a.ZCURRENCY AS currency,
    \\    p.ZNAME AS payee,
    \\    cat.ZNAME AS category, parent_cat.ZNAME AS parent_category,
    \\    COALESCE(tree.path, cat.ZNAME) AS category_path,
    \\    s.ZAMOUNT AS amount, t.ZNOTE AS note, s.ZNOTE AS split_note,
    \\    NULLIF(TRIM(t.ZCHECKNUMBER), '') AS check_number,
    \\
++ "    " ++ reconcile_status ++ " AS reconcile_status, " ++ is_transfer ++ " AS is_transfer\n" ++
    \\  FROM ZTRANSACTION t
    \\  JOIN ZACCOUNT a ON t.ZACCOUNT = a.Z_PK
    \\  LEFT JOIN ZUSERPAYEE p ON t.ZUSERPAYEE = p.Z_PK
    \\  LEFT JOIN ZCASHFLOWTRANSACTIONENTRY s ON s.ZPARENT = t.Z_PK
    \\  LEFT JOIN ZTAG cat ON s.ZCATEGORYTAG = cat.Z_PK
    \\    AND cat.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  LEFT JOIN ZTAG parent_cat ON cat.ZPARENTCATEGORY = parent_cat.Z_PK
    \\  LEFT JOIN tree ON tree.pk = cat.Z_PK
    \\  -- Scheduled reminders share ZTRANSACTION but have not happened.
    \\  WHERE t.Z_ENT IS NOT (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'SmartCashFlowTransaction')
    \\    AND (?1 IS NULL OR COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) >= ?1)
    \\    AND (?2 IS NULL OR COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) < ?2)
    \\    AND (?3 IS NULL OR UPPER(a.ZTYPENAME) IN (SELECT UPPER(value) FROM json_each(?3)))
    \\    AND (?4 IS NULL OR a.ZNAME IN (SELECT value FROM json_each(?4)))
    \\    AND (?5 IS NULL OR s.ZAMOUNT >= ?5)
    \\    AND (?6 IS NULL OR s.ZAMOUNT <= ?6)
    \\    AND (?7 IS NULL OR instr(lower(p.ZNAME), lower(?7)) > 0)
    \\    -- The path holds every ancestor, so a category matches its whole subtree.
    \\    AND (?8 IS NULL OR instr(lower(COALESCE(tree.path, cat.ZNAME)), lower(?8)) > 0)
    \\    AND (?9 IS NULL OR instr(lower(p.ZNAME), lower(?9)) > 0
    \\                    OR instr(lower(t.ZNOTE), lower(?9)) > 0
    \\                    OR instr(lower(s.ZNOTE), lower(?9)) > 0)
    \\
++ "    AND (?11 IS NULL OR " ++ reconcile_status ++ " IN (SELECT value FROM json_each(?11)))\n" ++
    "    AND (?13 IS NULL OR " ++ is_transfer ++ " = ?13)\n" ++
    \\    AND (?12 IS NULL OR TRIM(t.ZCHECKNUMBER) = ?12)
    \\), page AS (
    \\  SELECT * FROM matched ORDER BY ts DESC, transaction_id DESC, split_id LIMIT ?10
    \\), totals AS (
    \\  SELECT currency, ROUND(SUM(amount), 2) AS amount, COUNT(*) AS n,
    \\         COUNT(DISTINCT transaction_id) AS transactions
    \\  FROM matched GROUP BY currency
    \\)
    \\SELECT json_object(
    \\  'total_rows', (SELECT COUNT(*) FROM matched),
    \\  'truncated', json(CASE WHEN (SELECT COUNT(*) FROM matched) > ?10 THEN 'true' ELSE 'false' END),
    \\  'totals', json((SELECT json_group_array(json_object(
    \\    'currency', currency, 'amount', amount, 'rows', n, 'transactions', transactions
    \\  ) ORDER BY currency) FROM totals)),
    \\  'transactions', json((SELECT json_group_array(json_object(
    \\    'transaction_id', transaction_id,
    \\    'posted_date', date(ts + 978307200, 'unixepoch'),
    \\    'account_name', account_name,
    \\    'account_type', account_type,
    \\    'currency', currency,
    \\    'payee', payee,
    \\    'category', category,
    \\    'parent_category', parent_category,
    \\    'category_path', category_path,
    \\    'amount', ROUND(amount, 2),
    \\    'note', note,
    \\    'split_note', split_note,
    \\    'check_number', check_number,
    \\    'reconcile_status', reconcile_status,
    \\    'is_transfer', json(CASE WHEN is_transfer THEN 'true' ELSE 'false' END)
    \\  ) ORDER BY ts DESC, transaction_id DESC, split_id) FROM page))
    \\)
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
        text(try reconcileStatuses(arena, args)),
        text(try args.stringOrInteger("check_number")),
        if (try args.boolean("is_transfer")) |v| .{ .int = @intFromBool(v) } else .null,
    });
}

const ReconcileStatus = enum { reconciled, cleared, uncleared };

/// The wanted statuses as a JSON array, in lower case, or null for any.
fn reconcileStatuses(arena: std.mem.Allocator, args: *tools.Args) !?[]const u8 {
    const given = try args.stringList("reconcile_status") orelse return null;
    const names = try arena.alloc([]const u8, given.len);
    for (given, names) |item, *name| {
        const lowered = try std.ascii.allocLowerString(arena, item);
        const status = std.meta.stringToEnum(ReconcileStatus, lowered) orelse
            return args.fail("'reconcile_status' must be one of: reconciled, cleared, uncleared; got '{s}'", .{item});
        name.* = @tagName(status);
    }
    return try std.json.Stringify.valueAlloc(arena, names, .{});
}

fn text(v: ?[]const u8) @import("../sqlite.zig").Param {
    return if (v) |s| .{ .text = s } else .null;
}

/// Runs the tool, which must succeed, and returns its result object.
fn query(t: *tools.TestRun, arguments: []const u8) !std.json.ObjectMap {
    const result, const body = try t.invoke("query_transactions", arguments);
    if (result != .ok) {
        std.debug.print("query_transactions failed: {s}\n", .{body});
        return error.TestUnexpectedResult;
    }
    return (try std.json.parseFromSliceLeaky(std.json.Value, t.arena_state.allocator(), body, .{})).object;
}

fn transactions(t: *tools.TestRun, arguments: []const u8) ![]const std.json.Value {
    return (try query(t, arguments)).get("transactions").?.array.items;
}

/// The transaction id of each returned row, in order.
fn ids(t: *tools.TestRun, arguments: []const u8) ![]const i64 {
    const rows = try transactions(t, arguments);
    const out = try t.arena_state.allocator().alloc(i64, rows.len);
    for (rows, out) |row, *id| id.* = row.object.get("transaction_id").?.integer;
    return out;
}

const expectIds = struct {
    fn f(expected: []const i64, actual: []const i64) !void {
        try std.testing.expectEqualSlices(i64, expected, actual);
    }
}.f;

test "returns one row per split, newest first" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectIds(&.{ 115, 114, 113, 106, 101, 105, 104, 103, 102, 100, 100, 108, 110, 109, 112, 111, 111 }, try ids(t, "{}"));
    const rows = try transactions(t, "{}");
    try tools.expectField(rows[0], "currency", "USD");
    try tools.expectField(rows[11], "currency", "EUR");
    try tools.expectField(rows[9], "category", "Groceries");
    try tools.expectField(rows[9], "parent_category", "Food & Dining");
    try tools.expectField(rows[9], "category_path", "Food & Dining > Groceries");
    try tools.expectField(rows[9], "note", "weekly shop");
    try tools.expectField(rows[10], "split_note", "coffee beans");
    try tools.expectField(rows[10], "amount", -20.0);
    try tools.expectField(rows[15], "category_path", "Food & Dining > Groceries > Organic");
    try tools.expectField(rows[16], "category_path", "Food & Dining");
    try tools.expectField(rows[6], "category_path", null);
}

test "rows carry the check number, reconcile status and a transfer flag" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try transactions(t, "{}");
    var seen: usize = 0;
    for (rows) |row| {
        const expected: struct { ?[]const u8, []const u8, bool } = switch (row.object.get("transaction_id").?.integer) {
            100 => .{ "1042", "reconciled", false },
            // An empty check number is no check number.
            101 => .{ null, "cleared", false },
            102 => .{ null, "uncleared", false },
            // No status recorded; a transfer by its target account.
            103 => .{ null, "uncleared", true },
            // A transfer marked on the split.
            110 => .{ null, "uncleared", true },
            else => continue,
        };
        seen += 1;
        if (expected[0]) |number| try tools.expectField(row, "check_number", number) else try tools.expectField(row, "check_number", null);
        try tools.expectField(row, "reconcile_status", expected[1]);
        try tools.expectField(row, "is_transfer", expected[2]);
    }
    try std.testing.expectEqual(@as(usize, 6), seen);
}

test "reports how many rows matched and their sum, whatever the limit" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const cut = try query(t, "{\"limit\":\"2\"}");
    try std.testing.expectEqual(@as(usize, 2), cut.get("transactions").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 17), cut.get("total_rows").?.integer);
    try std.testing.expect(cut.get("truncated").?.bool);
    // One entry per currency, over every matching row, not only those returned.
    const totals = cut.get("totals").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), totals.len);
    try tools.expectField(totals[0], "currency", "EUR");
    try tools.expectField(totals[0], "amount", -40.0);
    try tools.expectField(totals[0], "rows", 1);
    try tools.expectField(totals[1], "currency", "USD");
    try tools.expectField(totals[1], "amount", 2370.25);
    try tools.expectField(totals[1], "rows", 16);
    try tools.expectField(totals[1], "transactions", 14);

    const whole = try query(t, "{\"payee_search\":\"luna\"}");
    try std.testing.expect(!whole.get("truncated").?.bool);
    try std.testing.expectEqual(@as(i64, 3), whole.get("total_rows").?.integer);
    try tools.expectField(whole.get("totals").?.array.items[0], "amount", -60.5);

    const nothing = try query(t, "{\"payee_search\":\"nobody\"}");
    try std.testing.expectEqual(@as(i64, 0), nothing.get("total_rows").?.integer);
    try std.testing.expectEqual(@as(usize, 0), nothing.get("totals").?.array.items.len);
    try std.testing.expectEqual(@as(usize, 0), nothing.get("transactions").?.array.items.len);
}

test "scheduled transactions are left out" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectIds(&.{}, try ids(t, "{\"text\":\"rent reminder\"}"));
}

test "dates are inclusive and fall back to the entered date" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    // 101 is at 23:00 on the end date; 106 is the next midnight.
    try expectIds(&.{ 101, 105, 104, 103 }, try ids(t, "{\"start_date\":\"2024-01-20\",\"end_date\":\"2024-01-31\"}"));
    const rows = try transactions(t, "{\"start_date\":\"2024-01-20\",\"end_date\":\"2024-01-31\"}");
    try tools.expectField(rows[2], "posted_date", "2024-01-20");
}

test "filters by account, amount, payee and text" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectIds(&.{ 115, 114, 101, 104, 112 }, try ids(t, "{\"account_names\":[\"Rewards Card\"]}"));
    try expectIds(&.{ 115, 114, 101, 104, 108, 112 }, try ids(t, "{\"account_types\":\"creditcard\"}"));
    try expectIds(&.{ 106, 101, 103, 100, 109 }, try ids(t, "{\"max_amount\":-45.5}"));
    try expectIds(&.{ 115, 114, 113, 102, 112 }, try ids(t, "{\"min_amount\":\"0\"}"));
    try expectIds(&.{ 101, 105, 112 }, try ids(t, "{\"payee_search\":\"LUNA\"}"));
    try expectIds(&.{100}, try ids(t, "{\"text\":\"Coffee\"}"));
    try expectIds(&.{ 100, 100 }, try ids(t, "{\"text\":\"weekly\"}"));
}

test "a category filter includes everything beneath that category" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectIds(&.{ 106, 101, 105, 100, 100, 108, 112, 111, 111 }, try ids(t, "{\"category\":\"food\"}"));
    // Organic is two levels below Food & Dining and one below Groceries.
    try expectIds(&.{ 106, 100, 111 }, try ids(t, "{\"category\":\"groceries\"}"));
    try expectIds(&.{111}, try ids(t, "{\"category\":\"Organic\"}"));
}

test "non-ASCII search text matches as written; case folding is ASCII-only" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectIds(&.{ 101, 105, 112 }, try ids(t, "{\"payee_search\":\"café\"}"));
    try expectIds(&.{ 101, 105, 112 }, try ids(t, "{\"payee_search\":\"CAFé\"}"));
    // SQLite's lower() folds ASCII only, so an upper-case É does not match é.
    try expectIds(&.{}, try ids(t, "{\"payee_search\":\"CAFÉ\"}"));
}

test "search text is literal: % and _ are not wildcards" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectIds(&.{}, try ids(t, "{\"payee_search\":\"%\"}"));
    try expectIds(&.{}, try ids(t, "{\"text\":\"_\"}"));
}

test "limit is validated" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const result, const message = try t.invoke("query_transactions", "{\"limit\":0}");
    try std.testing.expectEqual(tools.Result.failed, result);
    try std.testing.expectEqualStrings("Error: 'limit' must be between 1 and 1000, got 0", message);
}

test "filters by reconcile status" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectIds(&.{ 100, 100 }, try ids(t, "{\"reconcile_status\":[\"reconciled\"]}"));
    try expectIds(&.{101}, try ids(t, "{\"reconcile_status\":\"Cleared\"}"));
    try expectIds(&.{ 101, 100, 100 }, try ids(t, "{\"reconcile_status\":[\"cleared\",\"reconciled\"]}"));
    // Uncleared covers both a recorded 0 and no status at all.
    const uncleared = try query(t, "{\"reconcile_status\":[\"uncleared\"]}");
    try std.testing.expectEqual(@as(i64, 14), uncleared.get("total_rows").?.integer);

    const result, const message = try t.invoke("query_transactions", "{\"reconcile_status\":[\"pending\"]}");
    try std.testing.expectEqual(tools.Result.failed, result);
    try std.testing.expectEqualStrings("Error: 'reconcile_status' must be one of: reconciled, cleared, uncleared; got 'pending'", message);
}

test "filters by an exact check number, given as text or as a number" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectIds(&.{ 100, 100 }, try ids(t, "{\"check_number\":\"1042\"}"));
    try expectIds(&.{ 100, 100 }, try ids(t, "{\"check_number\":1042}"));
    // Part of a number is a different check.
    try expectIds(&.{}, try ids(t, "{\"check_number\":\"104\"}"));
}

test "filters transfers in or out, and the totals follow" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    var transfers: std.ArrayList(i64) = .empty;
    var others: std.ArrayList(i64) = .empty;
    const gpa = t.arena_state.allocator();
    for (try transactions(t, "{}")) |row| {
        const list = if (row.object.get("is_transfer").?.bool) &transfers else &others;
        try list.append(gpa, row.object.get("transaction_id").?.integer);
    }
    try std.testing.expect(std.mem.findScalar(i64, transfers.items, 103) != null);
    try std.testing.expect(std.mem.findScalar(i64, transfers.items, 110) != null);
    try expectIds(transfers.items, try ids(t, "{\"is_transfer\":true}"));
    try expectIds(others.items, try ids(t, "{\"is_transfer\":false}"));
    try expectIds(others.items, try ids(t, "{\"is_transfer\":\"false\"}"));

    const only = try query(t, "{\"is_transfer\":true}");
    try std.testing.expectEqual(@as(i64, @intCast(transfers.items.len)), only.get("total_rows").?.integer);

    const result, const message = try t.invoke("query_transactions", "{\"is_transfer\":\"maybe\"}");
    try std.testing.expectEqual(tools.Result.failed, result);
    try std.testing.expectEqualStrings("Error: 'is_transfer' must be true or false", message);
}

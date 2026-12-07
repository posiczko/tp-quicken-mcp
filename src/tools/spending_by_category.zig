//! spending_by_category: net spending per category over a date range,
//! rolled up to a chosen level of the category tree.
//! SQL ported from dweekly/quicken-mac-mcp (MIT), without transfers and
//! report-excluded transactions, keeping uncategorized spending as
//! "(Uncategorized)"; the tree rollup, refunds and further exclusions were
//! added here (ADR 0001, amendments).

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "spending_by_category",
    .description = "Net spending per category between two dates (inclusive), largest first. `level` picks the depth " ++
        "of the category tree to group at: 1 (default) is top-level categories, 2 their subcategories, and so on. " ++
        "Each row includes everything beneath its category; spending filed on a shallower category keeps its own " ++
        "row, so rows never overlap and always add up. `category` narrows to one category and everything beneath " ++
        "it. Counts money out (negative splits) minus refunds (money back on an expense category, also shown as " ++
        "`refunds`). Leaves out transfers, card payments and balance adjustments (Quicken's built-in Transfer and " ++
        "Adjustment categories), scheduled transactions and transactions excluded from reports. Each currency " ++
        "gets its own row, so totals never mix currencies. Defaults to checking and credit card accounts.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"start_date":{"type":"string","description":"First day, YYYY-MM-DD"},
    \\"end_date":{"type":"string","description":"Last day, YYYY-MM-DD"},
    \\"account_types":{"type":"array","items":{"type":"string"},"description":"Account types to include (default [\"CHECKING\",\"CREDITCARD\"])"},
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Accounts to include by exact name; overrides account_types"},
    \\"level":{"type":"integer","minimum":1,"maximum":32,"description":"Depth of the category tree to group at: 1 = top-level categories (default), 2 = their subcategories, and so on"},
    \\"category":{"type":"string","description":"Only categories whose path contains this, e.g. \"Groceries\": that category and everything beneath it"}
    \\},"required":["start_date","end_date"]}
    ,
    .handler = run,
};

// `anc` pairs every category with itself and each of its ancestors. A split
// is grouped under its ancestor at depth `level`, or under its own category
// when that is shallower.
const sql = "WITH RECURSIVE " ++ tools.category_tree ++
    \\, anc(pk, anc_pk) AS (
    \\  SELECT pk, pk FROM tree
    \\  UNION ALL
    \\  SELECT anc.pk, z.ZPARENTCATEGORY FROM anc JOIN ZTAG z ON z.Z_PK = anc.anc_pk
    \\  WHERE z.ZPARENTCATEGORY IS NOT NULL
    \\), spend AS (
    \\  SELECT COALESCE(node_cat.ZNAME, cat.ZNAME, '(Uncategorized)') AS category,
    \\         COALESCE(node.path, cat.ZNAME, '(Uncategorized)') AS category_path,
    \\         a.ZCURRENCY AS currency, s.ZAMOUNT AS amount, t.Z_PK AS transaction_id
    \\  FROM ZTRANSACTION t
    \\  JOIN ZACCOUNT a ON t.ZACCOUNT = a.Z_PK
    \\  JOIN ZCASHFLOWTRANSACTIONENTRY s ON s.ZPARENT = t.Z_PK
    \\  LEFT JOIN ZTAG cat ON s.ZCATEGORYTAG = cat.Z_PK
    \\    AND cat.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  LEFT JOIN tree leaf ON leaf.pk = cat.Z_PK
    \\  LEFT JOIN tree node ON node.pk = (
    \\    SELECT anc.anc_pk FROM anc JOIN tree up ON up.pk = anc.anc_pk
    \\    WHERE anc.pk = leaf.pk AND up.depth = MIN(?4, leaf.depth))
    \\  LEFT JOIN ZTAG node_cat ON node_cat.Z_PK = node.pk
    \\  WHERE COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) >= ?1
    \\    AND COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) < ?2
    \\    AND CASE WHEN ?5 IS NOT NULL THEN a.ZNAME IN (SELECT value FROM json_each(?5))
    \\             ELSE UPPER(a.ZTYPENAME) IN (SELECT UPPER(value) FROM json_each(?3)) END
    \\    -- Money out, plus money back on an expense category (ZTYPE 1) or a
    \\    -- business expense category (3): a refund, which Quicken's reports net.
    \\    AND (s.ZAMOUNT < 0 OR cat.ZTYPE IN (1, 3))
    \\    AND (?6 IS NULL OR instr(lower(COALESCE(leaf.path, cat.ZNAME)), lower(?6)) > 0)
    \\    AND t.ZTARGETACCOUNT IS NULL
    \\    AND t.ZSENDACCOUNT IS NULL
    \\    AND NULLIF(TRIM(s.ZTRANSFER), '') IS NULL
    \\    AND COALESCE(t.ZEXCLUDEFROMREPORTS, 0) = 0
    \\    AND t.Z_ENT IS NOT (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'SmartCashFlowTransaction')
    \\    -- Quicken's built-in Transfer group (card payments) and Adjustment move money
    \\    -- between accounts or fix balances; nothing beneath them is spending.
    \\    AND NOT EXISTS (
    \\      SELECT 1 FROM anc JOIN ZTAG z ON z.Z_PK = anc.anc_pk
    \\      WHERE anc.pk = cat.Z_PK AND z.ZTYPE = 0 AND z.ZINTERNALNAME IN ('Transfer', 'Adjustment'))
    \\    AND NOT (COALESCE(cat.ZTYPE, -1) = 0 AND cat.ZINTERNALNAME IN ('Transfer', 'Adjustment'))
    \\), totals AS (
    \\  SELECT category, category_path, currency, ROUND(SUM(amount), 2) AS total_amount,
    \\         ROUND(SUM(MAX(amount, 0)), 2) AS refunds,
    \\         COUNT(DISTINCT transaction_id) AS transaction_count
    \\  FROM spend GROUP BY category_path, currency
    \\)
    \\SELECT json_group_array(json_object(
    \\  'category', category,
    \\  'category_path', category_path,
    \\  'currency', currency,
    \\  'total_amount', total_amount,
    \\  'refunds', refunds,
    \\  'transaction_count', transaction_count
    \\) ORDER BY total_amount, category_path, currency)
    \\FROM totals
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const start = try args.requiredDate("start_date");
    const end = try args.requiredDate("end_date");
    if (end.startOfDay() < start.startOfDay()) return args.fail("'end_date' is before 'start_date'", .{});
    const level = try args.int("level", 1);
    if (level < 1 or level > 32) return args.fail("'level' must be between 1 and 32, got {d}", .{level});
    const account_types = try args.jsonList("account_types") orelse "[\"CHECKING\",\"CREDITCARD\"]";
    const account_names = try args.jsonList("account_names");
    const category = try args.string("category");

    return tools.queryJson(conn, arena, sql, &.{
        .{ .int = start.startOfDay() },
        .{ .int = end.endOfDayExclusive() },
        .{ .text = account_types },
        .{ .int = level },
        if (account_names) |n| .{ .text = n } else .null,
        if (category) |c| .{ .text = c } else .null,
    });
}

const january = "\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\"";
const both_months = "\"start_date\":\"2023-12-01\",\"end_date\":\"2024-01-31\"";

fn expectRow(row: std.json.Value, path: []const u8, currency: []const u8, total: f64) !void {
    try tools.expectField(row, "category_path", path);
    try tools.expectField(row, "currency", currency);
    try std.testing.expectApproxEqAbs(total, switch (row.object.get("total_amount").?) {
        .float => |f| f,
        .integer => |n| @as(f64, @floatFromInt(n)),
        else => return error.TestUnexpectedType,
    }, 0.0001);
}

test "groups January spending by top-level category" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("spending_by_category", "{" ++ january ++ "}");
    // Leaves out the salary (income), the transfer, the report-excluded
    // Cafe Luna visit and February's groceries.
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try expectRow(rows[0], "Food & Dining", "USD", -145.5);
    try tools.expectField(rows[0], "category", "Food & Dining");
    try tools.expectField(rows[0], "transaction_count", 2);
    try expectRow(rows[1], "(Uncategorized)", "USD", -12.25);
    try tools.expectField(rows[1], "category", "(Uncategorized)");
}

test "each level rolls up everything beneath it, and the levels add up" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const top = try t.rows("spending_by_category", "{" ++ both_months ++ "}");
    try std.testing.expectEqual(@as(usize, 3), top.len);
    try expectRow(top[0], "Food & Dining", "USD", -167.5);
    try tools.expectField(top[0], "transaction_count", 4);
    try expectRow(top[1], "Food & Dining", "EUR", -40.0);
    try expectRow(top[2], "(Uncategorized)", "USD", -12.25);

    // Level 2: Organic counts under Groceries, and the 7.00 filed directly
    // on Food & Dining keeps its own row, so the USD rows still sum to 167.50.
    const second = try t.rows("spending_by_category", "{" ++ both_months ++ ",\"level\":2}");
    try std.testing.expectEqual(@as(usize, 5), second.len);
    try expectRow(second[0], "Food & Dining > Groceries", "USD", -110.0);
    try tools.expectField(second[0], "category", "Groceries");
    try expectRow(second[1], "Food & Dining > Restaurants", "USD", -50.5);
    try expectRow(second[2], "Food & Dining > Restaurants", "EUR", -40.0);
    try expectRow(second[3], "(Uncategorized)", "USD", -12.25);
    try expectRow(second[4], "Food & Dining", "USD", -7.0);

    const third = try t.rows("spending_by_category", "{" ++ both_months ++ ",\"level\":\"3\"}");
    try std.testing.expectEqual(@as(usize, 6), third.len);
    try expectRow(third[0], "Food & Dining > Groceries", "USD", -80.0);
    try expectRow(third[3], "Food & Dining > Groceries > Organic", "USD", -30.0);
}

test "refunds are subtracted and shown" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("spending_by_category", "{" ++ both_months ++ ",\"level\":2}");
    try tools.expectField(rows[1], "refunds", 15.0);
    try tools.expectField(rows[0], "refunds", 0.0);
    // The salary is money in on an income category: never a refund.
    for (rows) |row| try std.testing.expect(std.mem.find(u8, row.object.get("category_path").?.string, "Salary") == null);
}

test "a category argument narrows to that category and everything beneath it" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("spending_by_category", "{" ++ both_months ++ ",\"level\":3,\"category\":\"groceries\"}");
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try expectRow(rows[0], "Food & Dining > Groceries", "USD", -80.0);
    try expectRow(rows[1], "Food & Dining > Groceries > Organic", "USD", -30.0);
}

test "filters accounts by name or type" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const card = try t.rows("spending_by_category", "{" ++ january ++ ",\"account_names\":[\"Rewards Card\"],\"account_types\":[\"CHECKING\"]}");
    try std.testing.expectEqual(@as(usize, 2), card.len);
    try expectRow(card[0], "Food & Dining", "USD", -45.5);
    const savings = try t.rows("spending_by_category", "{" ++ january ++ ",\"account_types\":[\"SAVINGS\"]}");
    try std.testing.expectEqual(@as(usize, 0), savings.len);
}

test "leaves out scheduled transactions, card payments and balance adjustments" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    // December holds a -200 card payment and a -5 adjustment; January a
    // scheduled -999 reminder. None is spending at any level.
    for ([_][]const u8{ "1", "2", "3" }) |level| {
        var buf: [128]u8 = undefined;
        const raw = try std.mem.print(&buf, "{{" ++ both_months ++ ",\"level\":{s}}}", .{level});
        var usd: f64 = 0;
        for (try t.rows("spending_by_category", raw)) |row| {
            const path = row.object.get("category_path").?.string;
            try std.testing.expect(std.mem.find(u8, path, "Transfer") == null);
            try std.testing.expect(std.mem.find(u8, path, "Adjustment") == null);
            if (std.mem.eql(u8, row.object.get("currency").?.string, "USD")) usd += switch (row.object.get("total_amount").?) {
                .float => |f| f,
                .integer => |n| @floatFromInt(n),
                else => return error.TestUnexpectedType,
            };
        }
        try std.testing.expectApproxEqAbs(@as(f64, -179.75), usd, 0.0001);
    }
}

test "level is validated" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const result, const message = try t.invoke("spending_by_category", "{" ++ january ++ ",\"level\":0}");
    try std.testing.expectEqual(tools.Result.failed, result);
    try std.testing.expectEqualStrings("Error: 'level' must be between 1 and 32, got 0", message);
}

test "requires an ordered date range" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const r1, const m1 = try t.invoke("spending_by_category", "{\"start_date\":\"2024-01-01\"}");
    try std.testing.expectEqual(tools.Result.failed, r1);
    try std.testing.expectEqualStrings("Error: 'end_date' is required (YYYY-MM-DD)", m1);
    const r2, const m2 = try t.invoke("spending_by_category", "{\"start_date\":\"2024-02-01\",\"end_date\":\"2024-01-01\"}");
    try std.testing.expectEqual(tools.Result.failed, r2);
    try std.testing.expectEqualStrings("Error: 'end_date' is before 'start_date'", m2);
}

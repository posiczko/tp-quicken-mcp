//! spending_by_category: outflows per category over a date range.
//! SQL ported from dweekly/quicken-mac-mcp (MIT): only negative splits,
//! without transfers and report-excluded transactions, keeping uncategorized
//! spending as "(Uncategorized)".

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "spending_by_category",
    .description = "Total spending per category between two dates (inclusive), largest first. Counts only money out " ++
        "(negative splits), and leaves out transfers, card payments and balance adjustments (Quicken's built-in " ++
        "Transfer and Adjustment categories), scheduled transactions and transactions excluded from reports. " ++
        "Each currency gets its own row, so totals never mix currencies. Defaults to checking and " ++
        "credit card accounts and to grouping by parent category.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"start_date":{"type":"string","description":"First day, YYYY-MM-DD"},
    \\"end_date":{"type":"string","description":"Last day, YYYY-MM-DD"},
    \\"account_types":{"type":"array","items":{"type":"string"},"description":"Account types to include (default [\"CHECKING\",\"CREDITCARD\"])"},
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Accounts to include by exact name; overrides account_types"},
    \\"group_by":{"type":"string","enum":["parent_category","category"],"description":"Group by parent category (default) or by subcategory"}
    \\},"required":["start_date","end_date"]}
    ,
    .handler = run,
};

const sql =
    \\WITH spend AS (
    \\  SELECT CASE WHEN ?4 = 'category' THEN COALESCE(cat.ZNAME, '(Uncategorized)')
    \\              ELSE COALESCE(parent_cat.ZNAME, cat.ZNAME, '(Uncategorized)') END AS category,
    \\         a.ZCURRENCY AS currency, s.ZAMOUNT AS amount, t.Z_PK AS transaction_id
    \\  FROM ZTRANSACTION t
    \\  JOIN ZACCOUNT a ON t.ZACCOUNT = a.Z_PK
    \\  JOIN ZCASHFLOWTRANSACTIONENTRY s ON s.ZPARENT = t.Z_PK
    \\  LEFT JOIN ZTAG cat ON s.ZCATEGORYTAG = cat.Z_PK
    \\    AND cat.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  LEFT JOIN ZTAG parent_cat ON cat.ZPARENTCATEGORY = parent_cat.Z_PK
    \\  WHERE COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) >= ?1
    \\    AND COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) < ?2
    \\    AND CASE WHEN ?5 IS NOT NULL THEN a.ZNAME IN (SELECT value FROM json_each(?5))
    \\             ELSE UPPER(a.ZTYPENAME) IN (SELECT UPPER(value) FROM json_each(?3)) END
    \\    AND s.ZAMOUNT < 0
    \\    AND t.ZTARGETACCOUNT IS NULL
    \\    AND t.ZSENDACCOUNT IS NULL
    \\    AND NULLIF(TRIM(s.ZTRANSFER), '') IS NULL
    \\    AND COALESCE(t.ZEXCLUDEFROMREPORTS, 0) = 0
    \\    AND t.Z_ENT IS NOT (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'SmartCashFlowTransaction')
    \\    -- Quicken's built-in Transfer group (card payments) and Adjustment move money
    \\    -- between accounts or fix balances; they are not spending.
    \\    AND NOT (COALESCE(cat.ZTYPE, -1) = 0 AND cat.ZINTERNALNAME IN ('Transfer', 'Adjustment'))
    \\    AND NOT (COALESCE(parent_cat.ZTYPE, -1) = 0 AND parent_cat.ZINTERNALNAME IN ('Transfer', 'Adjustment'))
    \\), totals AS (
    \\  SELECT category, currency, ROUND(SUM(amount), 2) AS total_amount,
    \\         COUNT(DISTINCT transaction_id) AS transaction_count
    \\  FROM spend GROUP BY category, currency
    \\)
    \\SELECT json_group_array(json_object(
    \\  'category', category,
    \\  'currency', currency,
    \\  'total_amount', total_amount,
    \\  'transaction_count', transaction_count
    \\) ORDER BY total_amount, category, currency)
    \\FROM totals
;

const GroupBy = enum { parent_category, category };

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const start = try args.requiredDate("start_date");
    const end = try args.requiredDate("end_date");
    if (end.startOfDay() < start.startOfDay()) return args.fail("'end_date' is before 'start_date'", .{});
    const group_by = try args.choice(GroupBy, "group_by") orelse .parent_category;
    const account_types = try args.jsonList("account_types") orelse "[\"CHECKING\",\"CREDITCARD\"]";
    const account_names = try args.jsonList("account_names");

    return tools.queryJson(conn, arena, sql, &.{
        .{ .int = start.startOfDay() },
        .{ .int = end.endOfDayExclusive() },
        .{ .text = account_types },
        .{ .text = @tagName(group_by) },
        if (account_names) |n| .{ .text = n } else .null,
    });
}

test "groups January spending by parent category" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("spending_by_category", "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\"}");
    // Leaves out the salary (income), the transfer, the report-excluded
    // Cafe Luna visit and February's groceries.
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try tools.expectField(rows[0], "category", "Food & Dining");
    try tools.expectField(rows[0], "total_amount", -145.5);
    try tools.expectField(rows[0], "transaction_count", 2);
    try tools.expectField(rows[0], "currency", "USD");
    try tools.expectField(rows[1], "category", "(Uncategorized)");
    try tools.expectField(rows[1], "total_amount", -12.25);
}

test "groups by subcategory and filters accounts" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const by_category = try t.rows("spending_by_category", "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\",\"group_by\":\"category\"}");
    try std.testing.expectEqual(@as(usize, 3), by_category.len);
    try tools.expectField(by_category[0], "category", "Groceries");
    try tools.expectField(by_category[0], "total_amount", -80.0);
    try tools.expectField(by_category[1], "category", "Restaurants");
    try tools.expectField(by_category[1], "total_amount", -65.5);

    const card = try t.rows("spending_by_category", "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\",\"account_names\":[\"Rewards Card\"],\"account_types\":[\"CHECKING\"]}");
    try std.testing.expectEqual(@as(usize, 2), card.len);
    try tools.expectField(card[0], "total_amount", -45.5);

    const savings = try t.rows("spending_by_category", "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\",\"account_types\":[\"SAVINGS\"]}");
    try std.testing.expectEqual(@as(usize, 0), savings.len);
}

test "keeps currencies apart and leaves scheduled transactions out" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("spending_by_category", "{\"start_date\":\"2023-12-01\",\"end_date\":\"2024-01-31\"}");
    // The scheduled -999 reminder on 2024-01-31 is not spending.
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try tools.expectField(rows[0], "category", "Food & Dining");
    try tools.expectField(rows[0], "currency", "USD");
    try tools.expectField(rows[0], "total_amount", -145.5);
    try tools.expectField(rows[1], "category", "Food & Dining");
    try tools.expectField(rows[1], "currency", "EUR");
    try tools.expectField(rows[1], "total_amount", -40.0);
    try tools.expectField(rows[1], "transaction_count", 1);
    try tools.expectField(rows[2], "category", "(Uncategorized)");
}

test "leaves out card payments and balance adjustments" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    for ([_][]const u8{ "parent_category", "category" }) |group_by| {
        var buf: [128]u8 = undefined;
        const raw = try std.mem.print(&buf, "{{\"start_date\":\"2023-12-01\",\"end_date\":\"2023-12-31\",\"group_by\":\"{s}\"}}", .{group_by});
        const rows = try t.rows("spending_by_category", raw);
        // Only the euro purchase on 2023-12-15 is spending.
        try std.testing.expectEqual(@as(usize, 1), rows.len);
        try tools.expectField(rows[0], "currency", "EUR");
    }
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

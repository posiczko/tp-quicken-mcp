//! spending_over_time: net spending per month or year, optionally broken
//! down by category. After dweekly/quicken-mac-mcp (MIT), but counted by
//! spending_by_category's own rows (`spend_cte`), so the two tools and
//! cash_flow agree.

const std = @import("std");
const tools = @import("../tools.zig");
const spending_by_category = @import("spending_by_category.zig");

pub const tool: tools.Tool = .{
    .name = "spending_over_time",
    .description = "Net spending per month (or per year) between two dates (inclusive), oldest first: use it for " ++
        "trends. Without `level` there is one row per period. With `level` each period is broken down by " ++
        "category at that depth of the category tree (1 = top-level categories), largest spending first, as in " ++
        "spending_by_category. `category` narrows to one category and everything beneath it, with or without " ++
        "`level`. Counted exactly as spending_by_category: money out minus refunds (also shown as `refunds`), " ++
        "without transfers, card payments, balance adjustments, scheduled transactions and transactions " ++
        "excluded from reports. Periods with no spending have no row. Each currency gets its own row. " ++
        "Defaults to the accounts in Quicken's reports: all except separate accounts and " ++
        "investment accounts that track only holdings. For income next to spending, use cash_flow.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"start_date":{"type":"string","description":"First day, YYYY-MM-DD"},
    \\"end_date":{"type":"string","description":"Last day, YYYY-MM-DD"},
    \\"period":{"type":"string","enum":["month","year"],"description":"Size of each row's period (default \"month\")"},
    \\"account_types":{"type":"array","items":{"type":"string"},"description":"Account types to include (default: the accounts in Quicken's reports)"},
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Accounts to include by exact name; overrides account_types"},
    \\"level":{"type":"integer","minimum":1,"maximum":32,"description":"Break each period down by category at this depth of the category tree (1 = top-level categories). Omit for one row per period."},
    \\"category":{"type":"string","description":"Only categories whose path contains this, e.g. \"Groceries\": that category and everything beneath it"}
    \\},"required":["start_date","end_date"]}
    ,
    .handler = run,
};

fn sql(comptime by_category: bool) []const u8 {
    const columns = if (by_category) "category, category_path, " else "";
    return "WITH RECURSIVE " ++ spending_by_category.spend_cte ++
        \\, totals AS (
        \\  SELECT strftime(?7, ts + 978307200, 'unixepoch') AS period, 
    ++ columns ++
        \\currency,
        \\         ROUND(SUM(amount), 2) AS total_amount,
        \\         ROUND(SUM(MAX(amount, 0)), 2) AS refunds,
        \\         COUNT(DISTINCT transaction_id) AS transaction_count
        \\  FROM spend GROUP BY period, 
    ++ (if (by_category) "category_path, " else "") ++
        \\currency
        \\)
        \\SELECT json_group_array(json_object(
        \\  'period', period,
        \\
    ++ (if (by_category) "  'category', category,\n  'category_path', category_path,\n" else "") ++
        \\  'currency', currency,
        \\  'total_amount', total_amount,
        \\  'refunds', refunds,
        \\  'transaction_count', transaction_count
        \\) ORDER BY period, total_amount, 
    ++ (if (by_category) "category_path, " else "") ++
        \\currency)
        \\FROM totals
    ;
}

const Period = enum { month, year };

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const start = try args.requiredDate("start_date");
    const end = try args.requiredDate("end_date");
    if (end.startOfDay() < start.startOfDay()) return args.fail("'end_date' is before 'start_date'", .{});
    const period = try args.choice(Period, "period") orelse .month;
    // 0 stands for "no breakdown"; a caller cannot send it.
    const level = try args.int("level", 0);
    const by_category = level != 0 or (args.map != null and args.map.?.contains("level") and args.map.?.get("level").? != .null);
    if (by_category and (level < 1 or level > 32)) return args.fail("'level' must be between 1 and 32, got {d}", .{level});
    const account_types = try args.jsonList("account_types");
    const account_names = try args.jsonList("account_names");
    const category = try args.string("category");

    return tools.queryJson(conn, arena, if (by_category) comptime sql(true) else comptime sql(false), &.{
        .{ .int = start.startOfDay() },
        .{ .int = end.endOfDayExclusive() },
        if (account_types) |n| .{ .text = n } else .null,
        .{ .int = @max(level, 1) },
        if (account_names) |n| .{ .text = n } else .null,
        if (category) |c| .{ .text = c } else .null,
        .{ .text = switch (period) {
            .month => "%Y-%m",
            .year => "%Y",
        } },
    });
}

const winter = "\"start_date\":\"2023-12-01\",\"end_date\":\"2024-02-29\"";

fn expectRow(row: std.json.Value, period: []const u8, currency: []const u8, total: f64) !void {
    try tools.expectField(row, "period", period);
    try tools.expectField(row, "currency", currency);
    try std.testing.expectApproxEqAbs(total, row.object.get("total_amount").?.float, 0.0001);
}

test "one row per month and currency, net of refunds" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("spending_over_time", "{" ++ winter ++ "}");
    try std.testing.expectEqual(@as(usize, 4), rows.len);
    try expectRow(rows[0], "2023-12", "EUR", -40.0);
    try expectRow(rows[1], "2023-12", "USD", -22.0);
    try tools.expectField(rows[1], "refunds", 15.0);
    try tools.expectField(rows[1], "transaction_count", 2);
    try expectRow(rows[2], "2024-01", "USD", -157.75);
    try expectRow(rows[3], "2024-02", "USD", -60.0);
    // Not broken down, so no category on the row.
    try std.testing.expect(rows[0].object.get("category_path") == null);
}

test "level breaks each period down by category" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("spending_over_time", "{" ++ winter ++ ",\"level\":1}");
    try std.testing.expectEqual(@as(usize, 5), rows.len);
    try expectRow(rows[2], "2024-01", "USD", -145.5);
    try tools.expectField(rows[2], "category", "Food & Dining");
    try tools.expectField(rows[2], "category_path", "Food & Dining");
    try expectRow(rows[3], "2024-01", "USD", -12.25);
    try tools.expectField(rows[3], "category_path", "(Uncategorized)");

    const deeper = try t.rows("spending_over_time", "{" ++ winter ++ ",\"level\":2,\"period\":\"year\"}");
    try expectRow(deeper[0], "2023", "EUR", -40.0);
    try tools.expectField(deeper[0], "category_path", "Food & Dining > Restaurants");
}

test "matches spending_by_category for the same dates, with and without a breakdown" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    var by_category: f64 = 0;
    for (try t.rows("spending_by_category", "{" ++ winter ++ "}")) |row| by_category += row.object.get("total_amount").?.float;
    for ([_][]const u8{ "", ",\"level\":3", ",\"period\":\"year\"" }) |extra| {
        var buf: [160]u8 = undefined;
        var over_time: f64 = 0;
        for (try t.rows("spending_over_time", try std.mem.print(&buf, "{{" ++ winter ++ "{s}}}", .{extra}))) |row| over_time += row.object.get("total_amount").?.float;
        try std.testing.expectApproxEqAbs(by_category, over_time, 0.0001);
    }
    try std.testing.expectApproxEqAbs(@as(f64, -279.75), by_category, 0.0001);
}

test "a category narrows to one branch, and period year groups by year" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const branch = try t.rows("spending_over_time", "{" ++ winter ++ ",\"category\":\"groceries\"}");
    try std.testing.expectEqual(@as(usize, 3), branch.len);
    try expectRow(branch[0], "2023-12", "USD", -30.0);
    try expectRow(branch[1], "2024-01", "USD", -80.0);
    try expectRow(branch[2], "2024-02", "USD", -60.0);

    const years = try t.rows("spending_over_time", "{" ++ winter ++ ",\"period\":\"year\",\"account_names\":[\"Everyday Checking\"]}");
    try std.testing.expectEqual(@as(usize, 2), years.len);
    try expectRow(years[0], "2023", "USD", -37.0);
    try expectRow(years[1], "2024", "USD", -160.0);
}

test "arguments are validated" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const r1, const m1 = try t.invoke("spending_over_time", "{" ++ winter ++ ",\"level\":0}");
    try std.testing.expectEqual(tools.Result.failed, r1);
    try std.testing.expectEqualStrings("Error: 'level' must be between 1 and 32, got 0", m1);
    const r2, const m2 = try t.invoke("spending_over_time", "{\"start_date\":\"2024-02-01\",\"end_date\":\"2024-01-01\"}");
    try std.testing.expectEqual(tools.Result.failed, r2);
    try std.testing.expectEqualStrings("Error: 'end_date' is before 'start_date'", m2);
}

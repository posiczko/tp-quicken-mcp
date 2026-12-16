//! cash_flow: income, spending and their net per month or year. Spending is
//! counted exactly as in spending_by_category (both use tools.counted_money),
//! so the two tools agree; income is every other counted amount, except
//! money in with no category on a credit card, plus the gains on sales.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "cash_flow",
    .description = "Income, spending and net per month (or per year) between two dates (inclusive), oldest first. " ++
        "`spending` is negative and matches spending_by_category for the same dates and accounts: money out, " ++
        "minus refunds. `income` is all other money in: paychecks, interest, dividends, gains on sales, deposits " ++
        "with no category, minus money out on an income category. `uncategorized_income` is the part of `income` " ++
        "with no category, which may be income or an unmarked transfer; say so when it is large. `realized_gain` " ++
        "is the part that is gains less losses on selling investments, not cash received; where no cost was " ++
        "recorded, the whole sale counts as gain. Money in with no category on a credit card is a payment or " ++
        "credit, and is left out. `net` is income plus spending. Leaves out transfers, card payments and balance " ++
        "adjustments (Quicken's built-in Transfer and Adjustment categories), scheduled transactions and " ++
        "transactions excluded from reports. Periods with no activity have no row. Each currency gets its own " ++
        "row, so totals never mix currencies. Defaults to the accounts in Quicken's reports: all except separate " ++
        "accounts and investment accounts that track only holdings.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"start_date":{"type":"string","description":"First day, YYYY-MM-DD"},
    \\"end_date":{"type":"string","description":"Last day, YYYY-MM-DD"},
    \\"period":{"type":"string","enum":["month","year"],"description":"Size of each row's period (default \"month\")"},
    \\"account_types":{"type":"array","items":{"type":"string"},"description":"Account types to include (default: the accounts in Quicken's reports)"},
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Accounts to include by exact name; overrides account_types"}
    \\},"required":["start_date","end_date"]}
    ,
    .handler = run,
};

const sql = "WITH RECURSIVE " ++ tools.category_tree ++ ", " ++ tools.category_ancestors ++
    \\, flow AS (
    \\  SELECT strftime(?5, COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) + 978307200, 'unixepoch') AS period,
    \\         a.ZCURRENCY AS currency, s.ZAMOUNT AS amount, t.Z_PK AS transaction_id,
    \\         
++ tools.is_spending ++
    \\ AS is_spending,
    \\         
++ tools.is_uncategorized ++
    \\ AS no_category,
    \\         0 AS is_gain
    \\  FROM ZTRANSACTION t
    \\  JOIN ZACCOUNT a ON t.ZACCOUNT = a.Z_PK
    \\  JOIN ZCASHFLOWTRANSACTIONENTRY s ON s.ZPARENT = t.Z_PK
    \\  LEFT JOIN ZTAG cat ON s.ZCATEGORYTAG = cat.Z_PK
    \\    AND cat.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  WHERE COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) >= ?1
    \\    AND COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) < ?2
    \\    AND 
++ tools.countedAccounts("?3", "?4") ++
    \\
    \\    -- Money in with no category on a credit card is a payment or a credit
    \\    -- that was never categorized. It is not income, so it is left out.
    \\    AND NOT (s.ZAMOUNT > 0 AND UPPER(a.ZTYPENAME) = 'CREDITCARD' AND 
++ tools.is_uncategorized ++
    \\)
    \\    AND 
++ tools.counted_money ++
    \\
    \\  UNION ALL
    \\  -- A trade that closes all or part of a lot: its money, less the cost that
    \\  -- left the lot. A trade over several lots splits its money by units. A
    \\  -- short position's cost is negative, so the same sum holds. Shares that
    \\  -- move without a trade (Remove Shares) have no gain, as in Quicken.
    \\  SELECT strftime(?5, COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) + 978307200, 'unixepoch'),
    \\         a.ZCURRENCY,
    \\         COALESCE(t.ZAMOUNT * ABS((COALESCE(m.ZBEFOREUNITS, 0) - COALESCE(m.ZAFTERUNITS, 0)) * 1.0
    \\           / NULLIF(t.ZUNITS, 0)), 0)
    \\           - (COALESCE(m.ZBEFORECOSTBASIS, 0) - COALESCE(m.ZAFTERCOSTBASIS, 0)),
    \\         t.Z_PK, 0, 0, 1
    \\  FROM ZLOTMOD m
    \\  JOIN ZTRANSACTION t ON m.ZTRANSACTION = t.Z_PK
    \\  JOIN ZACCOUNT a ON t.ZACCOUNT = a.Z_PK
    \\  WHERE COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) >= ?1
    \\    AND COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) < ?2
    \\    AND ABS(COALESCE(m.ZAFTERUNITS, 0)) < ABS(COALESCE(m.ZBEFOREUNITS, 0))
    \\    AND COALESCE(m.ZDELETIONCOUNT, 0) = 0
    \\    AND COALESCE(t.ZEXCLUDEFROMREPORTS, 0) = 0
    \\    AND EXISTS (
    \\      SELECT 1 FROM ZCASHFLOWTRANSACTIONENTRY s JOIN ZTAG c ON c.Z_PK = s.ZCATEGORYTAG
    \\      WHERE s.ZPARENT = t.Z_PK AND c.ZTYPE = 0 AND c.ZINTERNALNAME IN
    \\        ('Sell', 'Buy', 'Short Sell', 'Buy to Cover', 'Sell Bonds', 'Buy Bonds'))
    \\    AND 
++ tools.countedAccounts("?3", "?4") ++
    \\
    \\), totals AS (
    \\  SELECT period, currency,
    \\         ROUND(SUM(CASE WHEN is_spending THEN 0 ELSE amount END), 2) AS income,
    \\         ROUND(SUM(CASE WHEN NOT is_spending AND no_category THEN amount ELSE 0 END), 2) AS uncategorized_income,
    \\         ROUND(SUM(CASE WHEN is_gain THEN amount ELSE 0 END), 2) AS realized_gain,
    \\         ROUND(SUM(CASE WHEN is_spending THEN amount ELSE 0 END), 2) AS spending,
    \\         ROUND(SUM(amount), 2) AS net,
    \\         COUNT(DISTINCT transaction_id) AS transaction_count
    \\  FROM flow GROUP BY period, currency
    \\)
    \\SELECT json_group_array(json_object(
    \\  'period', period,
    \\  'currency', currency,
    \\  'income', income,
    \\  'uncategorized_income', uncategorized_income,
    \\  'realized_gain', realized_gain,
    \\  'spending', spending,
    \\  'net', net,
    \\  'transaction_count', transaction_count
    \\) ORDER BY period, currency)
    \\FROM totals
;

const Period = enum { month, year };

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const start = try args.requiredDate("start_date");
    const end = try args.requiredDate("end_date");
    if (end.startOfDay() < start.startOfDay()) return args.fail("'end_date' is before 'start_date'", .{});
    const period = try args.choice(Period, "period") orelse .month;
    const account_types = try args.jsonList("account_types");
    const account_names = try args.jsonList("account_names");

    return tools.queryJson(conn, arena, sql, &.{
        .{ .int = start.startOfDay() },
        .{ .int = end.endOfDayExclusive() },
        if (account_types) |n| .{ .text = n } else .null,
        if (account_names) |n| .{ .text = n } else .null,
        .{ .text = switch (period) {
            .month => "%Y-%m",
            .year => "%Y",
        } },
    });
}

const winter = "\"start_date\":\"2023-12-01\",\"end_date\":\"2024-02-29\"";

fn expectRow(row: std.json.Value, period: []const u8, currency: []const u8, income: f64, spending: f64) !void {
    try tools.expectField(row, "period", period);
    try tools.expectField(row, "currency", currency);
    inline for (.{ "income", "spending", "net" }, .{ income, spending, income + spending }) |name, expected| {
        try std.testing.expectApproxEqAbs(expected, switch (row.object.get(name).?) {
            .float => |f| f,
            .integer => |n| @as(f64, @floatFromInt(n)),
            else => return error.TestUnexpectedType,
        }, 0.0001);
    }
}

test "income, spending and net per month, one row per currency" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("cash_flow", "{" ++ winter ++ "}");
    try std.testing.expectEqual(@as(usize, 4), rows.len);
    // December: 37.00 of groceries less a 15.00 refund. The card payment and
    // the adjustment are not spending, and the refund is not income.
    try expectRow(rows[0], "2023-12", "EUR", 0, -40.0);
    try expectRow(rows[1], "2023-12", "USD", 0, -22.0);
    // January: the salary in; the transfer to savings, the report-excluded
    // visit and the scheduled reminder count on neither side.
    try expectRow(rows[2], "2024-01", "USD", 3000.0, -157.75);
    try tools.expectField(rows[2], "transaction_count", 4);
    try expectRow(rows[3], "2024-02", "USD", 0, -60.0);
}

test "income with no category is shown apart, and left out on credit cards" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("cash_flow", "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-03-31\"}");
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    // The salary has a category.
    try tools.expectField(rows[0], "uncategorized_income", 0.0);
    // March: a 250.00 deposit in checking counts and is flagged. The 75.00
    // and 20.00 credits on the card, one filed under Quicken's own
    // Uncategorized and one under nothing, are not income.
    try expectRow(rows[2], "2024-03", "USD", 250.0, 0);
    try tools.expectField(rows[2], "uncategorized_income", 250.0);
    try tools.expectField(rows[2], "transaction_count", 1);
}

test "spending matches spending_by_category for the same dates" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    var by_category: f64 = 0;
    for (try t.rows("spending_by_category", "{" ++ winter ++ ",\"level\":2}")) |row| {
        if (std.mem.eql(u8, row.object.get("currency").?.string, "USD")) by_category += row.object.get("total_amount").?.float;
    }
    var by_month: f64 = 0;
    for (try t.rows("cash_flow", "{" ++ winter ++ "}")) |row| {
        if (std.mem.eql(u8, row.object.get("currency").?.string, "USD")) by_month += row.object.get("spending").?.float;
    }
    try std.testing.expectApproxEqAbs(@as(f64, -239.75), by_month, 0.0001);
    try std.testing.expectApproxEqAbs(by_category, by_month, 0.0001);
}

test "period year groups by calendar year" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("cash_flow", "{" ++ winter ++ ",\"period\":\"year\"}");
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try expectRow(rows[0], "2023", "EUR", 0, -40.0);
    try expectRow(rows[1], "2023", "USD", 0, -22.0);
    try expectRow(rows[2], "2024", "USD", 3000.0, -217.75);
}

test "filters accounts by name or type" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const checking = try t.rows("cash_flow", "{" ++ winter ++ ",\"account_names\":[\"Everyday Checking\"],\"account_types\":[\"SAVINGS\"]}");
    try std.testing.expectEqual(@as(usize, 3), checking.len);
    try expectRow(checking[0], "2023-12", "USD", 0, -37.0);
    try expectRow(checking[1], "2024-01", "USD", 3000.0, -100.0);
    const savings = try t.rows("cash_flow", "{" ++ winter ++ ",\"account_types\":[\"SAVINGS\"]}");
    try std.testing.expectEqual(@as(usize, 0), savings.len);
}

test "period and the date range are validated" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const r1, const m1 = try t.invoke("cash_flow", "{" ++ winter ++ ",\"period\":\"week\"}");
    try std.testing.expectEqual(tools.Result.failed, r1);
    try std.testing.expectEqualStrings("Error: 'period' must be one of: month, year; got 'week'", m1);
    const r2, const m2 = try t.invoke("cash_flow", "{\"start_date\":\"2024-02-01\",\"end_date\":\"2024-01-01\"}");
    try std.testing.expectEqual(tools.Result.failed, r2);
    try std.testing.expectEqualStrings("Error: 'end_date' is before 'start_date'", m2);
    const r3, const m3 = try t.invoke("cash_flow", "{\"end_date\":\"2024-01-01\"}");
    try std.testing.expectEqual(tools.Result.failed, r3);
    try std.testing.expectEqualStrings("Error: 'start_date' is required (YYYY-MM-DD)", m3);
}

test "by default every summing tool counts the accounts used in reports, of any type" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const dates = "\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\"";
    const sums = [_]struct { []const u8, []const u8 }{
        .{ "cash_flow", "spending" },
        .{ "spending_over_time", "total_amount" },
        .{ "spending_by_category", "total_amount" },
    };
    // As savings the checking account still counts; then the card is left out.
    for ([_]struct { [:0]const u8, f64 }{
        .{ "UPDATE ZACCOUNT SET ZTYPENAME = 'SAVINGS' WHERE Z_PK = 1", -157.75 },
        .{ "UPDATE ZACCOUNT SET ZUSEDINREPORTS = 0 WHERE Z_PK = 2", -100.0 },
    }) |step| {
        try t.change(step[0]);
        for (sums) |tool_field| {
            var sum: f64 = 0;
            for (try t.rows(tool_field[0], "{" ++ dates ++ "}")) |row| sum += row.object.get(tool_field[1]).?.float;
            try std.testing.expectApproxEqAbs(step[1], sum, 0.0001);
        }
    }
    // Asking for a type or an account by name still includes it.
    const card = try t.rows("cash_flow", "{" ++ dates ++ ",\"account_types\":[\"CREDITCARD\"]}");
    try tools.expectField(card[0], "spending", -57.75);
}

test "money out on an income category lowers income instead of being spending" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const dates = "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\"}";
    try t.change("UPDATE ZCASHFLOWTRANSACTIONENTRY SET ZCATEGORYTAG = 13 WHERE Z_PK = 1002");
    const flow = try t.rows("cash_flow", dates);
    try expectRow(flow[0], "2024-01", "USD", 2954.5, -112.25);
    for ([_][]const u8{ "spending_by_category", "spending_over_time" }) |tool_name| {
        var sum: f64 = 0;
        for (try t.rows(tool_name, dates)) |row| sum += row.object.get("total_amount").?.float;
        try std.testing.expectApproxEqAbs(@as(f64, -112.25), sum, 0.0001);
    }
}

test "buying and selling shares is neither spending nor income, but dividends are income" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    // Quicken's built-in share movements have type 0, and dividends type 2.
    try t.change(
        \\INSERT INTO ZTAG VALUES (900, 76, 0, NULL, 'Investments', 'Investments'), (901, 76, 0, 900, 'Buy', 'Buy'),
        \\  (902, 76, 0, 900, 'Sell', 'Sell'), (903, 76, 2, 900, 'Dividend Income', 'Dividend Income');
        \\INSERT INTO ZTRANSACTION (Z_PK, Z_ENT, ZACCOUNT, ZENTEREDDATE) VALUES
        \\  (900, 80, 5, 727401600), (901, 80, 5, 727401600), (902, 80, 5, 727401600);
        \\INSERT INTO ZCASHFLOWTRANSACTIONENTRY (Z_PK, Z_ENT, ZCATEGORYTAG, ZPARENT, ZAMOUNT) VALUES
        \\  (9000, 16, 901, 900, -5000.0), (9001, 16, 902, 901, 6000.0), (9002, 16, 903, 902, 7.0);
    );
    const dates = "\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\"";
    const all = try t.rows("cash_flow", "{" ++ dates ++ "}");
    try expectRow(all[0], "2024-01", "USD", 3007.0, -157.75);
    // Nor when the account is asked for by name.
    const brokerage = try t.rows("cash_flow", "{" ++ dates ++ ",\"account_names\":[\"Brokerage\"]}");
    try expectRow(brokerage[0], "2024-01", "USD", 7.0, 0.0);
    for ([_][]const u8{ "spending_by_category", "spending_over_time" }) |tool_name| {
        var sum: f64 = 0;
        for (try t.rows(tool_name, "{" ++ dates ++ "}")) |row| sum += row.object.get("total_amount").?.float;
        try std.testing.expectApproxEqAbs(@as(f64, -157.75), sum, 0.0001);
    }
}

test "an account that tracks only holdings counts only when asked for" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try t.change(
        \\INSERT INTO ZTAG VALUES (900, 76, 2, NULL, 'Dividend Income', 'Dividend Income');
        \\INSERT INTO ZTRANSACTION (Z_PK, Z_ENT, ZACCOUNT, ZENTEREDDATE) VALUES (900, 80, 5, 727401600), (901, 80, 5, 727401600);
        \\INSERT INTO ZCASHFLOWTRANSACTIONENTRY (Z_PK, Z_ENT, ZCATEGORYTAG, ZPARENT, ZAMOUNT) VALUES
        \\  (9000, 16, 900, 900, 7.0), (9001, 16, NULL, 901, -5000.0);
        \\UPDATE ZACCOUNT SET ZSIMPLEINVESTING = 1 WHERE Z_PK = 5;
    );
    const dates = "\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\"";
    try expectRow((try t.rows("cash_flow", "{" ++ dates ++ "}"))[0], "2024-01", "USD", 3000.0, -157.75);
    for ([_][]const u8{ "spending_by_category", "spending_over_time" }) |tool_name| {
        var sum: f64 = 0;
        for (try t.rows(tool_name, "{" ++ dates ++ "}")) |row| sum += row.object.get("total_amount").?.float;
        try std.testing.expectApproxEqAbs(@as(f64, -157.75), sum, 0.0001);
    }
    const asked = try t.rows("cash_flow", "{" ++ dates ++ ",\"account_names\":[\"Brokerage\"]}");
    try expectRow(asked[0], "2024-01", "USD", 7.0, -5000.0);
}

test "gains and losses on sales are income, shown apart" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try t.change(
        \\INSERT INTO ZTAG VALUES (900, 76, 0, NULL, 'Investments', 'Investments'), (901, 76, 0, 900, 'Buy', 'Buy'),
        \\  (902, 76, 0, 900, 'Sell', 'Sell'), (903, 76, 0, 900, 'Buy to Cover', 'Buy to Cover'),
        \\  (904, 76, 0, 900, 'Remove Shares', 'Remove Shares');
        \\INSERT INTO ZTRANSACTION (Z_PK, Z_ENT, ZACCOUNT, ZENTEREDDATE, ZAMOUNT, ZUNITS, ZEXCLUDEFROMREPORTS) VALUES
        \\  (900, 80, 5, 727401600, -1000.0, 10, 0), (901, 80, 5, 727401600, 900.0, -6, 0),
        \\  (902, 80, 5, 727401600, -240.0, 1, 0), (903, 80, 5, 727401600, 0.0, -2, 0),
        \\  (904, 80, 5, 727401600, 500.0, -1, 1);
        \\INSERT INTO ZCASHFLOWTRANSACTIONENTRY (Z_PK, Z_ENT, ZCATEGORYTAG, ZPARENT, ZAMOUNT) VALUES
        \\  (9000, 16, 901, 900, -1000.0), (9001, 16, 902, 901, 900.0), (9002, 16, 903, 902, -240.0),
        \\  (9003, 16, 904, 903, 0.0), (9004, 16, 902, 904, 500.0);
        \\INSERT INTO ZLOTMOD VALUES
        \\  -- Buying opens a lot: no gain.
        \\  (900, 1, 900, 0, 0, 10, 0, 1000.0),
        \\  -- Six shares sold for 900 out of two lots: 4 that cost 400, 2 that cost 350. A gain of 150.
        \\  (901, 1, 901, 0, 10, 6, 1000.0, 600.0), (902, 2, 901, 0, 2, 0, 350.0, 0),
        \\  -- Sold short for 300 and bought back for 240. A gain of 60.
        \\  (903, 3, 902, 0, -1, 0, -300.0, 0),
        \\  -- Shares that left without a sale, and a sale excluded from reports: no gain.
        \\  (904, 1, 903, 0, 6, 4, 600.0, 400.0), (905, 4, 904, 0, 1, 0, 1.0, 0);
    );
    const dates = "\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\"";
    const all = try t.rows("cash_flow", "{" ++ dates ++ "}");
    try expectRow(all[0], "2024-01", "USD", 3210.0, -157.75);
    try tools.expectField(all[0], "realized_gain", 210.0);
    const card = try t.rows("cash_flow", "{" ++ dates ++ ",\"account_types\":[\"CHECKING\"]}");
    try tools.expectField(card[0], "realized_gain", 0.0);
}

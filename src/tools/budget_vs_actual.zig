//! budget_vs_actual: spending targets next to what was spent, per category.
//! The actual side is spending_by_category's own rows (`spend_cte`), so the
//! two tools agree. How Quicken stores targets was inferred from a real file
//! (ADR 0001, amendments).

const std = @import("std");
const tools = @import("../tools.zig");
const spending_by_category = @import("spending_by_category.zig");

pub const tool: tools.Tool = .{
    .name = "budget_vs_actual",
    .description = "Compare a Quicken budget's spending targets with actual spending, for whole months. Returns an " ++
        "object: `budget` (its name), `currency`, `start_month` and `end_month` (the months compared: months the " ++
        "budget does not cover are left out), `total` and `categories`, most over budget first. Each has " ++
        "`target`, `actual` and `remaining` (negative when over budget); categories also have `percent_used` " ++
        "(null without a target). Unlike in the other tools, spending is POSITIVE here. `budget` is null when no " ++
        "budget covers those months: say so, and call list_budgets to see which months have one. `level` picks " ++
        "the depth of the category tree: 1 (default) is top-level categories. Each row includes everything " ++
        "beneath its category. At deeper levels a parent keeps a row for what its subcategories do not account " ++
        "for, so rows never overlap and always add up. Spending without a target is included, with `target` 0. " ++
        "Actual spending is counted exactly as in spending_by_category, in the budget's currency only. Income " ++
        "targets and rollover are not included. In the current month `actual` is only the spending so far. " ++
        "Defaults to checking and credit card accounts.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"start_month":{"type":"string","description":"First month, YYYY-MM"},
    \\"end_month":{"type":"string","description":"Last month, YYYY-MM; the same as start_month for a single month"},
    \\"budget":{"type":"string","description":"Budget name, ignoring case. Omit to use the newest budget that covers these months."},
    \\"level":{"type":"integer","minimum":1,"maximum":32,"description":"Depth of the category tree to group at: 1 = top-level categories (default), 2 = their subcategories, and so on"},
    \\"category":{"type":"string","description":"Only categories whose path contains this, e.g. \"Groceries\": that category and everything beneath it"},
    \\"account_types":{"type":"array","items":{"type":"string"},"description":"Account types to count spending in (default [\"CHECKING\",\"CREDITCARD\"])"},
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Accounts to count spending in, by exact name; overrides account_types"}
    \\},"required":["start_month","end_month"]}
    ,
    .handler = run,
};

/// Parameters ?1 to ?6 are those of `spend_cte`; ?7 is the budget's name, ?8
/// and ?9 the first and last month as YYYYMM.
///
/// A parent's target includes its subcategories, but Quicken leaves it alone
/// when only those are edited, so a branch is worth the larger of the parent's
/// own target and the sum beneath it. That has to be worked out from the
/// deepest categories up, which a recursive query cannot do by grouping.
/// `fold` walks the categories one at a time instead, deepest first, keeping
/// the sums for their parents in a JSON object.
const sql = "WITH RECURSIVE " ++ spending_by_category.spend_cte ++
    \\, targets AS (
    \\  SELECT l.ZBUDGET AS budget, l.ZCATEGORYTAG AS pk, g.ZEFFECTIVEDATENUM AS month, SUM(g.ZAMOUNT) AS amount
    \\  FROM ZBUDGETTARGET g JOIN ZBUDGETLINEITEM l ON l.Z_PK = g.ZLINEITEM
    \\  WHERE COALESCE(g.ZDELETIONCOUNT, 0) = 0 AND COALESCE(l.ZDELETIONCOUNT, 0) = 0
    \\  GROUP BY 1, 2, 3
    \\), chosen AS (
    \\  SELECT b.ZNAME AS name, b.ZCURRENCY AS currency, b.Z_PK AS pk,
    \\         MAX(MIN(g.month), ?8) AS lo, MIN(MAX(g.month), ?9) AS hi
    \\  FROM ZBUDGET b JOIN targets g ON g.budget = b.Z_PK
    \\  WHERE COALESCE(b.ZDELETIONCOUNT, 0) = 0 AND (?7 IS NULL OR lower(b.ZNAME) = lower(?7))
    \\  GROUP BY b.Z_PK HAVING MIN(g.month) <= ?9 AND MAX(g.month) >= ?8
    \\  ORDER BY MAX(g.month) DESC, b.Z_PK DESC LIMIT 1
    \\), planned AS (
    \\  -- Spending only: income targets are negative and belong to income categories.
    \\  SELECT g.pk, g.month, g.amount
    \\  FROM targets g JOIN chosen ON g.budget = chosen.pk AND g.month BETWEEN chosen.lo AND chosen.hi
    \\  JOIN ZTAG cat ON cat.Z_PK = g.pk
    \\  WHERE g.amount <> 0 AND (cat.ZTYPE IN (1, 3) OR (cat.ZTYPE = 0 AND cat.ZINTERNALNAME = 'Uncategorized'))
    \\), nodes AS (
    \\  -- Ancestors too: one without a target of its own still passes sums up.
    \\  SELECT DISTINCT anc.anc_pk AS pk, planned.month FROM planned JOIN anc ON anc.pk = planned.pk
    \\), steps AS MATERIALIZED (
    \\  SELECT ROW_NUMBER() OVER (ORDER BY nodes.month, tree.depth DESC, nodes.pk) AS n, nodes.pk,
    \\         COALESCE(planned.amount, 0) AS own,
    \\         '$."' || nodes.month || '/' || nodes.pk || '"' AS slot,
    \\         '$."' || nodes.month || '/' || COALESCE(z.ZPARENTCATEGORY, 0) || '"' AS parent_slot
    \\  FROM nodes JOIN tree ON tree.pk = nodes.pk JOIN ZTAG z ON z.Z_PK = nodes.pk
    \\  LEFT JOIN planned ON planned.pk = nodes.pk AND planned.month = nodes.month
    \\), fold(n, pk, target, beneath, sums) AS (
    \\  SELECT 0, NULL, 0, 0, '{}'
    \\  UNION ALL
    \\  SELECT steps.n, steps.pk,
    \\         MAX(steps.own, COALESCE(json_extract(fold.sums, steps.slot), steps.own)),
    \\         COALESCE(json_extract(fold.sums, steps.slot), 0),
    \\         json_set(fold.sums, steps.parent_slot, COALESCE(json_extract(fold.sums, steps.parent_slot), 0)
    \\           + MAX(steps.own, COALESCE(json_extract(fold.sums, steps.slot), steps.own)))
    \\  FROM fold JOIN steps ON steps.n = fold.n + 1
    \\), lines AS (
    \\  -- What each category adds to its branch, grouped as spend_cte groups.
    \\  SELECT CASE WHEN leaf_cat.ZTYPE = 0 THEN '(Uncategorized)' ELSE node_cat.ZNAME END AS category,
    \\         CASE WHEN leaf_cat.ZTYPE = 0 THEN '(Uncategorized)' ELSE node.path END AS category_path,
    \\         fold.target - fold.beneath AS target, 0 AS actual
    \\  FROM fold JOIN tree leaf ON leaf.pk = fold.pk
    \\  JOIN ZTAG leaf_cat ON leaf_cat.Z_PK = leaf.pk
    \\  JOIN tree node ON node.pk = (
    \\    SELECT anc.anc_pk FROM anc JOIN tree up ON up.pk = anc.anc_pk
    \\    WHERE anc.pk = leaf.pk AND up.depth = MIN(?4, leaf.depth))
    \\  JOIN ZTAG node_cat ON node_cat.Z_PK = node.pk
    \\  WHERE ?6 IS NULL OR instr(lower(leaf.path), lower(?6)) > 0
    \\  UNION ALL
    \\  -- Quicken's own Uncategorized and no category at all are one line here.
    \\  SELECT CASE WHEN built_in.pk IS NULL THEN spend.category ELSE '(Uncategorized)' END,
    \\         CASE WHEN built_in.pk IS NULL THEN spend.category_path ELSE '(Uncategorized)' END,
    \\         0, -spend.amount
    \\  FROM spend JOIN chosen ON spend.currency = chosen.currency
    \\    AND CAST(strftime('%Y%m', spend.ts + 978307200, 'unixepoch') AS INTEGER) BETWEEN chosen.lo AND chosen.hi
    \\  LEFT JOIN (SELECT MIN(Z_PK) AS pk, ZNAME AS name FROM ZTAG
    \\             WHERE ZTYPE = 0 AND ZINTERNALNAME = 'Uncategorized' GROUP BY ZNAME) built_in
    \\    ON built_in.name = spend.category_path
    \\), totals AS (
    \\  SELECT category, category_path, ROUND(SUM(target), 2) AS target, ROUND(SUM(actual), 2) AS actual,
    \\         ROUND(SUM(target) - SUM(actual), 2) AS remaining
    \\  FROM lines GROUP BY category_path
    \\)
    \\SELECT json_object(
    \\  'budget', (SELECT name FROM chosen),
    \\  'currency', (SELECT currency FROM chosen),
    \\  'start_month', (SELECT substr(lo, 1, 4) || '-' || substr(lo, 5, 2) FROM chosen),
    \\  'end_month', (SELECT substr(hi, 1, 4) || '-' || substr(hi, 5, 2) FROM chosen),
    \\  'total', json((SELECT json_object(
    \\    'target', ROUND(COALESCE(SUM(target), 0), 2),
    \\    'actual', ROUND(COALESCE(SUM(actual), 0), 2),
    \\    'remaining', ROUND(COALESCE(SUM(target) - SUM(actual), 0), 2)) FROM lines HAVING EXISTS (SELECT 1 FROM chosen))),
    \\  'categories', json((SELECT json_group_array(json_object(
    \\    'category', category,
    \\    'category_path', category_path,
    \\    'target', target,
    \\    'actual', actual,
    \\    'remaining', remaining,
    \\    'percent_used', CASE WHEN target > 0 THEN ROUND(100.0 * actual / target, 1) END
    \\  ) ORDER BY remaining, category_path) FROM totals WHERE target <> 0 OR actual <> 0)))
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const start = try args.requiredMonth("start_month");
    const end = try args.requiredMonth("end_month");
    if (end.monthNumber() < start.monthNumber()) return args.fail("'end_month' is before 'start_month'", .{});
    const budget = try args.string("budget");
    const level = try args.int("level", 1);
    if (level < 1 or level > 32) return args.fail("'level' must be between 1 and 32, got {d}", .{level});
    const account_types = try args.jsonList("account_types") orelse "[\"CHECKING\",\"CREDITCARD\"]";
    const account_names = try args.jsonList("account_names");
    const category = try args.string("category");

    return tools.queryJson(conn, arena, sql, &.{
        .{ .int = start.startOfDay() },
        .{ .int = end.endOfMonthExclusive() },
        .{ .text = account_types },
        .{ .int = level },
        if (account_names) |n| .{ .text = n } else .null,
        if (category) |c| .{ .text = c } else .null,
        if (budget) |b| .{ .text = b } else .null,
        .{ .int = start.monthNumber() },
        .{ .int = end.monthNumber() },
    });
}

const january = "\"start_month\":\"2024-01\",\"end_month\":\"2024-01\"";

fn object(t: *tools.TestRun, arguments: []const u8) !std.json.Value {
    const result, const text = try t.invoke("budget_vs_actual", arguments);
    if (result != .ok) {
        std.debug.print("budget_vs_actual failed: {s}\n", .{text});
        return error.TestUnexpectedResult;
    }
    return std.json.parseFromSliceLeaky(std.json.Value, t.arena_state.allocator(), text, .{});
}

fn expectAmounts(row: std.json.Value, target: comptime_float, actual: comptime_float, remaining: comptime_float) !void {
    try tools.expectField(row, "target", target);
    try tools.expectField(row, "actual", actual);
    try tools.expectField(row, "remaining", remaining);
}

fn expectCategory(row: std.json.Value, path: []const u8, target: comptime_float, actual: comptime_float, remaining: comptime_float) !void {
    try tools.expectField(row, "category_path", path);
    try expectAmounts(row, target, actual, remaining);
}

test "compares top-level targets with spending, most over budget first" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const r = try object(t, "{" ++ january ++ "}");
    try tools.expectField(r, "budget", "2024 Budget");
    try tools.expectField(r, "currency", "USD");
    try tools.expectField(r, "start_month", "2024-01");
    try tools.expectField(r, "end_month", "2024-01");
    // Income, deleted and orphaned targets are left out. The target on
    // Quicken's own Uncategorized meets the spending with no category.
    const rows = r.object.get("categories").?.array.items;
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try expectCategory(rows[0], "(Uncategorized)", 10.0, 12.25, -2.25);
    try tools.expectField(rows[0], "percent_used", 122.5);
    try expectCategory(rows[1], "Consulting Costs", 25.0, 0.0, 25.0);
    try expectCategory(rows[2], "Food & Dining", 300.0, 145.5, 154.5);
    try tools.expectField(rows[2], "category", "Food & Dining");
    try expectAmounts(r.object.get("total").?, 335.0, 157.75, 177.25);
}

test "a parent keeps what its subcategories do not account for, and every level adds up" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const r = try object(t, "{" ++ january ++ ",\"level\":2,\"category\":\"food\"}");
    const rows = r.object.get("categories").?.array.items;
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try expectCategory(rows[0], "Food & Dining > Restaurants", 40.0, 65.5, -25.5);
    try expectCategory(rows[1], "Food & Dining > Groceries", 150.0, 80.0, 70.0);
    try expectCategory(rows[2], "Food & Dining", 110.0, 0.0, 110.0);
    try expectAmounts(r.object.get("total").?, 300.0, 145.5, 154.5);

    for ([_][]const u8{ "1", "2", "3" }) |level| {
        const raw = try t.arena_state.allocator().print("{{" ++ january ++ ",\"level\":{s}}}", .{level});
        try expectAmounts((try object(t, raw)).object.get("total").?, 335.0, 157.75, 177.25);
    }
}

test "subcategories that add up to more than their parent win" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const feb = try object(t, "{\"start_month\":\"2024-02\",\"end_month\":\"2024-02\"}");
    const rows = feb.object.get("categories").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try expectCategory(rows[0], "Food & Dining", 110.0, 60.0, 50.0);

    // Through a category with no line of its own: Organic is under Groceries.
    const dec = try object(t, "{\"start_month\":\"2023-12\",\"end_month\":\"2023-12\"}");
    try tools.expectField(dec, "budget", "2023 Budget");
    const december = dec.object.get("categories").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), december.len);
    // The euro spending in December is not in the budget's currency.
    try expectCategory(december[0], "Food & Dining", 20.0, 22.0, -2.0);
}

test "only the months a budget covers are compared" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const r = try object(t, "{\"start_month\":\"2023-06\",\"end_month\":\"2024-12\"}");
    try tools.expectField(r, "budget", "2024 Budget");
    try tools.expectField(r, "start_month", "2024-01");
    try tools.expectField(r, "end_month", "2024-02");
    try expectAmounts(r.object.get("total").?, 445.0, 217.75, 227.25);

    const named = try object(t, "{\"start_month\":\"2023-06\",\"end_month\":\"2024-12\",\"budget\":\"2023 budget\"}");
    try tools.expectField(named, "budget", "2023 Budget");
    try tools.expectField(named, "end_month", "2023-12");
}

test "no budget for the months is an empty comparison, not zero targets" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    for ([_][]const u8{
        // Only the deleted budget has March.
        "{\"start_month\":\"2024-03\",\"end_month\":\"2024-03\"}",
        "{" ++ january ++ ",\"budget\":\"2023 Budget\"}",
    }) |raw| {
        const r = try object(t, raw);
        try tools.expectField(r, "budget", null);
        try tools.expectField(r, "start_month", null);
        try tools.expectField(r, "total", null);
        try std.testing.expectEqual(@as(usize, 0), r.object.get("categories").?.array.items.len);
    }
}

test "actual matches spending_by_category for the same months and accounts" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    for ([_][]const u8{ "", ",\"account_names\":[\"Rewards Card\"]", ",\"category\":\"groceries\"" }) |extra| {
        const arena = t.arena_state.allocator();
        var spent: f64 = 0;
        const raw = try arena.print("{{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-02-29\"{s}}}", .{extra});
        for (try t.rows("spending_by_category", raw)) |row| spent -= row.object.get("total_amount").?.float;
        const r = try object(t, try arena.print("{{\"start_month\":\"2024-01\",\"end_month\":\"2024-02\"{s}}}", .{extra}));
        try std.testing.expectApproxEqAbs(spent, r.object.get("total").?.object.get("actual").?.float, 0.0001);
    }
}

test "arguments are validated" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    for ([_][2][]const u8{
        .{ "{\"start_month\":\"2024-01\"}", "Error: 'end_month' is required (YYYY-MM)" },
        .{ "{\"start_month\":\"2024-01-01\",\"end_month\":\"2024-01\"}", "Error: 'start_month' must be a month in YYYY-MM format, got '2024-01-01'" },
        .{ "{\"start_month\":\"2024-02\",\"end_month\":\"2024-01\"}", "Error: 'end_month' is before 'start_month'" },
        .{ "{" ++ january ++ ",\"level\":0}", "Error: 'level' must be between 1 and 32, got 0" },
    }) |case| {
        const result, const message = try t.invoke("budget_vs_actual", case[0]);
        try std.testing.expectEqual(tools.Result.failed, result);
        try std.testing.expectEqualStrings(case[1], message);
    }
}

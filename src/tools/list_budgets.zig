//! list_budgets: the budgets in the file and the months each one covers.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "list_budgets",
    .description = "List Quicken's budgets, newest first, with `name`, `currency`, `first_month` and `last_month` " ++
        "(YYYY-MM, the months it has targets for) and `category_count` (categories with a target in any month). " ++
        "Use it to see which months have a budget before calling budget_vs_actual.",
    .input_schema =
    \\{"type":"object","properties":{}}
    ,
    .handler = run,
};

const sql =
    \\WITH budgets AS (
    \\  SELECT b.Z_PK AS pk, b.ZNAME AS name, b.ZCURRENCY AS currency,
    \\         MIN(g.ZEFFECTIVEDATENUM) AS first_month, MAX(g.ZEFFECTIVEDATENUM) AS last_month,
    \\         COUNT(DISTINCT CASE WHEN g.ZAMOUNT <> 0 THEN l.ZCATEGORYTAG END) AS category_count
    \\  FROM ZBUDGET b
    \\  -- Deleting a budget, a line or a target in Quicken can leave its row behind.
    \\  LEFT JOIN ZBUDGETLINEITEM l ON l.ZBUDGET = b.Z_PK AND COALESCE(l.ZDELETIONCOUNT, 0) = 0
    \\  LEFT JOIN ZBUDGETTARGET g ON g.ZLINEITEM = l.Z_PK AND COALESCE(g.ZDELETIONCOUNT, 0) = 0
    \\  WHERE COALESCE(b.ZDELETIONCOUNT, 0) = 0
    \\  GROUP BY b.Z_PK
    \\)
    \\SELECT json_group_array(json_object(
    \\  'name', name,
    \\  'currency', currency,
    \\  'first_month', substr(first_month, 1, 4) || '-' || substr(first_month, 5, 2),
    \\  'last_month', substr(last_month, 1, 4) || '-' || substr(last_month, 5, 2),
    \\  'category_count', category_count
    \\) ORDER BY last_month DESC, pk DESC)
    \\FROM budgets
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, _: *tools.Args) ![]const u8 {
    return tools.queryJson(conn, arena, sql, &.{});
}

test "lists live budgets, newest first, with the months they cover" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_budgets", "{}");
    // The deleted budget is left out.
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try tools.expectField(rows[0], "name", "2024 Budget");
    try tools.expectField(rows[0], "currency", "USD");
    try tools.expectField(rows[0], "first_month", "2024-01");
    try tools.expectField(rows[0], "last_month", "2024-02");
    // Food, Groceries, Restaurants, Salary, Consulting and Uncategorized.
    try tools.expectField(rows[0], "category_count", 6);
    try tools.expectField(rows[1], "name", "2023 Budget");
    try tools.expectField(rows[1], "last_month", "2023-12");
}

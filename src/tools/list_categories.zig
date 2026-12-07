//! list_categories: income and expense categories with their parents.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "list_categories",
    .description = "List Quicken categories as a tree: each category is followed by everything beneath it, with its " ++
        "parent, its `path` from the top (e.g. \"Food & Dining > Groceries\") and its `depth` (1 = top level). Types are expense, income, business_expense, business_income, or other for Quicken's " ++
        "built-in groups (Transfer, Adjustment, Investments, Uncategorized). Filtering by expense or income " ++
        "includes the business categories of that kind.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"type":{"type":"string","enum":["expense","income","business_expense","business_income"],"description":"Only categories of this type; expense and income include their business counterparts"}
    \\}}
    ,
    .handler = run,
};

const sql = "WITH RECURSIVE " ++ tools.category_tree ++
    \\
    \\SELECT json_group_array(json_object(
    \\  'id', c.Z_PK,
    \\  'name', c.ZNAME,
    \\  'internal_name', c.ZINTERNALNAME,
    \\  'type', CASE c.ZTYPE WHEN 1 THEN 'expense' WHEN 2 THEN 'income'
    \\    WHEN 3 THEN 'business_expense' WHEN 4 THEN 'business_income' ELSE 'other' END,
    \\  'parent_category', p.ZNAME,
    \\  'path', COALESCE(tree.path, c.ZNAME),
    \\  'depth', tree.depth
    \\) ORDER BY COALESCE(tree.path, c.ZNAME), c.Z_PK)
    \\FROM ZTAG c
    \\LEFT JOIN ZTAG p ON c.ZPARENTCATEGORY = p.Z_PK
    \\LEFT JOIN tree ON tree.pk = c.Z_PK
    \\WHERE c.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  AND (?1 IS NULL OR c.ZTYPE IN (SELECT value FROM json_each(?1)))
;

/// Quicken's ZTAG.ZTYPE: 1 expense, 2 income, 3 business expense,
/// 4 business income, 0 its built-in groups.
const CategoryType = enum { expense, income, business_expense, business_income };

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const ztypes: ?[]const u8 = if (try args.choice(CategoryType, "type")) |t| switch (t) {
        .expense => "[1,3]",
        .income => "[2,4]",
        .business_expense => "[3]",
        .business_income => "[4]",
    } else null;
    return tools.queryJson(conn, arena, sql, &.{if (ztypes) |v| .{ .text = v } else .null});
}

test "lists categories, parents before their subcategories, without user tags" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_categories", "{}");
    const names = [_][]const u8{ "Adjustment", "Client Fees", "Consulting Costs", "Food & Dining", "Groceries", "Organic", "Restaurants", "Salary", "Transfer", "Credit Card Payment", "Uncategorized" };
    try std.testing.expectEqual(names.len, rows.len);
    for (names, rows) |name, row| try tools.expectField(row, "name", name);
    try tools.expectField(rows[0], "type", "other");
    try tools.expectField(rows[1], "type", "business_income");
    try tools.expectField(rows[2], "type", "business_expense");
    try tools.expectField(rows[3], "parent_category", null);
    try tools.expectField(rows[4], "parent_category", "Food & Dining");
    try tools.expectField(rows[3], "path", "Food & Dining");
    try tools.expectField(rows[3], "depth", 1);
    // Every level is listed under its parent, however deep.
    try tools.expectField(rows[5], "parent_category", "Groceries");
    try tools.expectField(rows[5], "path", "Food & Dining > Groceries > Organic");
    try tools.expectField(rows[5], "depth", 3);
    try tools.expectField(rows[7], "type", "income");
    try tools.expectField(rows[9], "parent_category", "Transfer");
}

test "filters by type, business categories included, and rejects unknown types" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 5), (try t.rows("list_categories", "{\"type\":\"expense\"}")).len);
    try std.testing.expectEqual(@as(usize, 2), (try t.rows("list_categories", "{\"type\":\"income\"}")).len);
    const business = try t.rows("list_categories", "{\"type\":\"business_expense\"}");
    try std.testing.expectEqual(@as(usize, 1), business.len);
    try tools.expectField(business[0], "name", "Consulting Costs");
    try std.testing.expectEqual(@as(usize, 1), (try t.rows("list_categories", "{\"type\":\"business_income\"}")).len);

    const result, const text = try t.invoke("list_categories", "{\"type\":\"transfer\"}");
    try std.testing.expectEqual(tools.Result.failed, result);
    try std.testing.expectEqualStrings("Error: 'type' must be one of: expense, income, business_expense, business_income; got 'transfer'", text);
}

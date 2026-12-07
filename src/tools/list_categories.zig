//! list_categories: income and expense categories with their parents.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "list_categories",
    .description = "List Quicken categories with their parent category, each parent followed by its " ++
        "subcategories. Optionally only expense or income categories.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"type":{"type":"string","enum":["expense","income"],"description":"Only categories of this type"}
    \\}}
    ,
    .handler = run,
};

const sql =
    \\SELECT json_group_array(json_object(
    \\  'id', c.Z_PK,
    \\  'name', c.ZNAME,
    \\  'internal_name', c.ZINTERNALNAME,
    \\  'type', CASE c.ZTYPE WHEN 1 THEN 'expense' WHEN 2 THEN 'income' ELSE 'other' END,
    \\  'parent_category', p.ZNAME
    \\) ORDER BY COALESCE(p.ZNAME, c.ZNAME), p.ZNAME IS NOT NULL, c.ZNAME)
    \\FROM ZTAG c
    \\LEFT JOIN ZTAG p ON c.ZPARENTCATEGORY = p.Z_PK
    \\WHERE c.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  AND (?1 IS NULL OR c.ZTYPE = ?1)
;

const CategoryType = enum { expense, income };

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const ztype: ?i64 = if (try args.choice(CategoryType, "type")) |t| switch (t) {
        .expense => 1,
        .income => 2,
    } else null;
    return tools.queryJson(conn, arena, sql, &.{if (ztype) |v| .{ .int = v } else .null});
}

test "lists categories, parents before their subcategories, without user tags" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_categories", "{}");
    try std.testing.expectEqual(@as(usize, 4), rows.len);
    try tools.expectField(rows[0], "name", "Food & Dining");
    try tools.expectField(rows[0], "parent_category", null);
    try tools.expectField(rows[1], "name", "Groceries");
    try tools.expectField(rows[1], "parent_category", "Food & Dining");
    try tools.expectField(rows[2], "name", "Restaurants");
    try tools.expectField(rows[3], "name", "Salary");
    try tools.expectField(rows[3], "type", "income");
}

test "filters by type and rejects unknown types" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const income = try t.rows("list_categories", "{\"type\":\"income\"}");
    try std.testing.expectEqual(@as(usize, 1), income.len);
    try std.testing.expectEqual(@as(usize, 3), (try t.rows("list_categories", "{\"type\":\"expense\"}")).len);

    const result, const text = try t.invoke("list_categories", "{\"type\":\"transfer\"}");
    try std.testing.expectEqual(tools.Result.failed, result);
    try std.testing.expectEqualStrings("Error: 'type' must be one of: expense, income; got 'transfer'", text);
}

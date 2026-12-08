//! list_renaming_rules: Quicken's payee renaming rules, which turn the name
//! a bank sends into the payee the user wants. New here; the table and its
//! columns were read from a real Quicken for Mac file.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "list_renaming_rules",
    .description = "List Quicken's payee renaming rules: a downloaded transaction whose bank name matches `pattern` " ++
        "gets the payee `renamed_to`. Each rule also has `original_statement_name` and `original_quicken_name` (the " ++
        "name it was made from; the one its type does not use is null), `rule_type` (`quicken_name` when the rule matches the name Quicken shows, " ++
        "`statement_name` when it matches the bank's raw name), `last_used_date` (null if never used) and " ++
        "`created_date`. Use it to explain why a payee " ++
        "has the name it has. For the category a payee gets, see list_quickfill_rules.",
    .input_schema =
    \\{"type":"object","properties":{}}
    ,
    .handler = run,
};

const sql =
    \\SELECT json_group_array(json_object(
    \\  'pattern', r.ZRULEPATTERN,
    \\  'renamed_to', r.ZTARGETPAYEENAME,
    \\  -- Quicken stores the name a rule does not use as ''.
    \\  'original_statement_name', NULLIF(r.ZORIGINALSTATEMENTNAME, ''),
    \\  'original_quicken_name', NULLIF(r.ZORIGINALQUICKENNAME, ''),
    \\  -- Inferred from a real file (ADR 0001); an unknown type keeps its number.
    \\  'rule_type', CASE r.ZRULETYPE WHEN 1 THEN 'quicken_name' WHEN 2 THEN 'statement_name'
    \\    ELSE CAST(r.ZRULETYPE AS TEXT) END,
    \\  'last_used_date', date(r.ZRULELASTUSEDDATE + 978307200, 'unixepoch'),
    \\  'created_date', date(r.ZCREATIONTIMESTAMP + 978307200, 'unixepoch')
    \\) ORDER BY r.ZTARGETPAYEENAME COLLATE NOCASE, r.ZRULEPATTERN, r.Z_PK)
    \\FROM ZRENAMINGRULE r
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    _ = args;
    return tools.queryJson(conn, arena, sql, &.{});
}

test "lists renaming rules by the name they rename to" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_renaming_rules", "{}");
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try tools.expectField(rows[0], "pattern", "SQ *CAFE LUNA");
    try tools.expectField(rows[0], "renamed_to", "Café Luna");
    // Quicken stores the name a rule does not use as ''.
    try tools.expectField(rows[0], "original_statement_name", "SQ *CAFE LUNA 0042");
    try tools.expectField(rows[0], "original_quicken_name", null);
    try tools.expectField(rows[0], "rule_type", "statement_name");
    // Never used.
    try tools.expectField(rows[0], "last_used_date", null);
    try tools.expectField(rows[0], "created_date", "2023-12-10");
    try tools.expectField(rows[1], "pattern", "Wholefds Mkt");
    try tools.expectField(rows[1], "renamed_to", "Whole Foods");
    try tools.expectField(rows[1], "original_statement_name", null);
    try tools.expectField(rows[1], "original_quicken_name", "Wholefds Mkt");
    try tools.expectField(rows[1], "rule_type", "quicken_name");
    try tools.expectField(rows[1], "last_used_date", "2024-01-31");
    try tools.expectField(rows[1], "created_date", "2023-12-05");
    // A type with no known name keeps Quicken's number, as text.
    try tools.expectField(rows[2], "renamed_to", "Zeta Parking");
    try tools.expectField(rows[2], "rule_type", "7");
}

test "takes no arguments" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const result, _ = try t.invoke("list_renaming_rules", "{\"limit\":5}");
    try std.testing.expectEqual(tools.Result.failed, result);
}

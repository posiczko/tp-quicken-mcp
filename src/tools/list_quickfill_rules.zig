//! list_quickfill_rules: Quicken's QuickFill rules, which memorise the
//! category, transfer account, amount and memo a payee's transactions get.
//! New here; the tables and their columns were read from a real Quicken for
//! Mac file.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "list_quickfill_rules",
    .description = "List Quicken's QuickFill rules: what Quicken fills in for a payee's new transactions. Optionally " ++
        "keep only payees whose name contains `payee_search`, ignoring case. Returns an object: `rules` (at most " ++
        "`limit` rows, ordered by payee), `total_rows` (how many rules matched in all) and `truncated` (whether " ++
        "more rules follow this page). To read them all, call again with `offset` raised by `limit`. Each rule " ++
        "has `payee`, `amount` (null when the rule sets none), `last_used_date`, `use_for_downloaded` (whether it " ++
        "applies to downloaded transactions), `locked` (true when Quicken will not change the rule from new transactions) " ++
        "and `splits`, each with `category` (its full path), `transfer_account`, `amount` and `memo`. One payee " ++
        "can have several rules. For how a bank's name becomes a payee, see list_renaming_rules.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"payee_search":{"type":"string","description":"Text the rule's payee name must contain"},
    \\"limit":{"type":"integer","minimum":1,"maximum":500,"description":"Maximum rows (default 50)"},
    \\"offset":{"type":"integer","minimum":0,"description":"Rules to skip before the first row (default 0)"}
    \\}}
    ,
    .handler = run,
};

const sql = "WITH RECURSIVE " ++ tools.category_tree ++
    \\, matched AS (
    \\  SELECT r.Z_PK AS pk, r.ZPAYEENAME AS payee, r.ZAMOUNT AS amount, r.ZLASTUSEDTIMESTAMP AS last_ts,
    \\         r.ZUSEFORDOWNLOADEDTRANSACTIONS AS downloaded, r.ZISNOTEDITABLEBYTRANSACTIONS AS locked
    \\  FROM ZQUICKFILLRULE r
    \\  -- Quicken keeps a deleted rule's row and raises its deletion count.
    \\  WHERE COALESCE(r.ZDELETIONCOUNT, 0) = 0
    \\    AND (?1 IS NULL OR instr(lower(r.ZPAYEENAME), lower(?1)) > 0)
    \\), page AS (
    \\  SELECT * FROM matched ORDER BY payee COLLATE NOCASE, pk LIMIT ?2 OFFSET ?3
    \\)
    \\SELECT json_object(
    \\  'total_rows', (SELECT COUNT(*) FROM matched),
    \\  'truncated', json(CASE WHEN (SELECT COUNT(*) FROM matched) > ?3 + ?2 THEN 'true' ELSE 'false' END),
    \\  'rules', json((SELECT json_group_array(json_object(
    \\    'payee', page.payee,
    \\    -- Quicken stores "no amount" as 0.
    \\    'amount', ROUND(NULLIF(page.amount, 0), 2),
    \\    'last_used_date', date(page.last_ts + 978307200, 'unixepoch'),
    \\    'use_for_downloaded', json(CASE WHEN page.downloaded = 1 THEN 'true' ELSE 'false' END),
    \\    'locked', json(CASE WHEN page.locked = 1 THEN 'true' ELSE 'false' END),
    \\    'splits', json((SELECT json_group_array(json_object(
    \\      'category', tree.path,
    \\      'transfer_account', a.ZNAME,
    \\      'amount', ROUND(NULLIF(s.ZAMOUNT, 0), 2),
    \\      'memo', NULLIF(s.ZMEMO, '')
    \\    ) ORDER BY s.ZSEQUENCENUMBER, s.Z_PK)
    \\    FROM ZQUICKFILLRULESPLITENTRY s
    \\    LEFT JOIN tree ON tree.pk = s.ZCATEGORYTAG
    \\    LEFT JOIN ZACCOUNT a ON a.Z_PK = s.ZTRANSFERACCOUNT
    \\    WHERE s.ZQUICKFILLRULE = page.pk))
    \\  ) ORDER BY page.payee COLLATE NOCASE, page.pk) FROM page))
    \\)
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const payee_search = try args.string("payee_search");
    const limit = try args.int("limit", 50);
    if (limit < 1 or limit > 500) return args.fail("'limit' must be between 1 and 500, got {d}", .{limit});
    const offset = try args.int("offset", 0);
    if (offset < 0) return args.fail("'offset' must be 0 or more, got {d}", .{offset});
    return tools.queryJson(conn, arena, sql, &.{
        if (payee_search) |p| .{ .text = p } else .null,
        .{ .int = limit },
        .{ .int = offset },
    });
}

fn list(t: *tools.TestRun, arguments: []const u8) !std.json.ObjectMap {
    const result, const body = try t.invoke("list_quickfill_rules", arguments);
    if (result != .ok) return error.TestUnexpectedResult;
    return (try std.json.parseFromSliceLeaky(std.json.Value, t.arena_state.allocator(), body, .{})).object;
}

fn splitsOf(rule: std.json.Value) []const std.json.Value {
    return rule.object.get("splits").?.array.items;
}

test "lists every rule by payee, with its splits" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const found = try list(t, "{}");
    const rules = found.get("rules").?.array.items;
    try std.testing.expectEqual(@as(usize, 5), rules.len);
    try std.testing.expectEqual(@as(i64, 5), found.get("total_rows").?.integer);
    try std.testing.expect(!found.get("truncated").?.bool);

    try tools.expectField(rules[0], "payee", "ACME Corp");
    try tools.expectField(rules[0], "amount", 3000.0);
    try tools.expectField(rules[0], "last_used_date", "2024-01-15");
    try tools.expectField(rules[0], "use_for_downloaded", false);
    try tools.expectField(rules[0], "locked", false);
    try std.testing.expectEqual(@as(usize, 1), splitsOf(rules[0]).len);
    try tools.expectField(splitsOf(rules[0])[0], "category", "Salary");
    try tools.expectField(splitsOf(rules[0])[0], "transfer_account", null);
    try tools.expectField(splitsOf(rules[0])[0], "amount", 3000.0);
    try tools.expectField(splitsOf(rules[0])[0], "memo", null);

    // Nothing memorised but the payee: every flag and date is NULL.
    try tools.expectField(rules[1], "payee", "Card Services");
    try tools.expectField(rules[1], "amount", null);
    try tools.expectField(rules[1], "last_used_date", null);
    try tools.expectField(rules[1], "use_for_downloaded", false);
    try tools.expectField(rules[1], "locked", false);
    try tools.expectField(splitsOf(rules[1])[0], "category", null);
    try tools.expectField(splitsOf(rules[1])[0], "amount", null);
}

test "a transfer rule names the account, not a category" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rules = (try list(t, "{\"payee_search\":\"savings\"}")).get("rules").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), rules.len);
    try tools.expectField(rules[0], "payee", "Transfer to Savings");
    try tools.expectField(rules[0], "amount", -500.0);
    try tools.expectField(splitsOf(rules[0])[0], "category", null);
    try tools.expectField(splitsOf(rules[0])[0], "transfer_account", "Old Savings");
}

test "one payee can have several rules, and a rule several splits in order" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const found = try list(t, "{\"payee_search\":\"WHOLE\"}");
    const rules = found.get("rules").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), rules.len);

    // A stored amount of 0 means the rule sets none. The split of a rule
    // that no longer exists is not attached to anything.
    try tools.expectField(rules[0], "amount", null);
    try tools.expectField(rules[0], "last_used_date", "2024-02-01");
    try tools.expectField(rules[0], "use_for_downloaded", true);
    try std.testing.expectEqual(@as(usize, 1), splitsOf(rules[0]).len);
    try tools.expectField(splitsOf(rules[0])[0], "category", "Food & Dining > Groceries");
    try tools.expectField(splitsOf(rules[0])[0], "amount", null);

    try tools.expectField(rules[1], "amount", -100.0);
    try tools.expectField(rules[1], "locked", true);
    const splits = splitsOf(rules[1]);
    try std.testing.expectEqual(@as(usize, 2), splits.len);
    try tools.expectField(splits[0], "category", "Food & Dining > Groceries > Organic");
    try tools.expectField(splits[0], "amount", -80.0);
    try tools.expectField(splits[0], "memo", null);
    try tools.expectField(splits[1], "category", "Food & Dining > Restaurants");
    try tools.expectField(splits[1], "amount", -20.0);
    try tools.expectField(splits[1], "memo", "coffee beans");
}

test "a rule deleted in Quicken is not listed or counted" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const found = try list(t, "{\"payee_search\":\"whole\"}");
    const rules = found.get("rules").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), rules.len);
    try std.testing.expectEqual(@as(i64, 2), found.get("total_rows").?.integer);
    for (rules) |rule| try std.testing.expect(splitsOf(rule).len > 0);
}

test "the limit never hides how many matched" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const found = try list(t, "{\"limit\":2}");
    try std.testing.expectEqual(@as(usize, 2), found.get("rules").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 5), found.get("total_rows").?.integer);
    try std.testing.expect(found.get("truncated").?.bool);

    const none = try list(t, "{\"payee_search\":\"zzz\"}");
    try std.testing.expectEqual(@as(usize, 0), none.get("rules").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 0), none.get("total_rows").?.integer);
    try std.testing.expect(!none.get("truncated").?.bool);
}

test "offset pages through the rules, and truncated says whether more follow" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const second = try list(t, "{\"limit\":2,\"offset\":2}");
    const rules = second.get("rules").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), rules.len);
    try tools.expectField(rules[0], "payee", "Transfer to Savings");
    try tools.expectField(rules[1], "payee", "Whole Foods");
    try std.testing.expectEqual(@as(i64, 5), second.get("total_rows").?.integer);
    try std.testing.expect(second.get("truncated").?.bool);

    // The last page: one rule left, nothing after it.
    const last = try list(t, "{\"limit\":2,\"offset\":4}");
    try std.testing.expectEqual(@as(usize, 1), last.get("rules").?.array.items.len);
    try tools.expectField(last.get("rules").?.array.items[0], "amount", -100.0);
    try std.testing.expect(!last.get("truncated").?.bool);

    // Past the end: no rows, and the count still says how many there are.
    const past = try list(t, "{\"offset\":99}");
    try std.testing.expectEqual(@as(usize, 0), past.get("rules").?.array.items.len);
    try std.testing.expectEqual(@as(i64, 5), past.get("total_rows").?.integer);
    try std.testing.expect(!past.get("truncated").?.bool);

    const r, const m = try t.invoke("list_quickfill_rules", "{\"offset\":-1}");
    try std.testing.expectEqual(tools.Result.failed, r);
    try std.testing.expectEqualStrings("Error: 'offset' must be 0 or more, got -1", m);
}

test "limit is validated and unknown arguments are rejected" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const r1, const m1 = try t.invoke("list_quickfill_rules", "{\"limit\":0}");
    try std.testing.expectEqual(tools.Result.failed, r1);
    try std.testing.expectEqualStrings("Error: 'limit' must be between 1 and 500, got 0", m1);
    const r2, _ = try t.invoke("list_quickfill_rules", "{\"query\":\"a\"}");
    try std.testing.expectEqual(tools.Result.failed, r2);
}

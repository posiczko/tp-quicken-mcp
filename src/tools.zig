//! The tool registry. Each tool parses its arguments, opens the database
//! through the Connection, and returns its result as JSON text built by
//! SQLite's JSON functions. Argument handling (`Args`) comes from
//! tp-things3-mcp: clients sometimes send numbers as strings or arrays as
//! JSON-encoded strings, and empty strings count as absent.

const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const quicken_db = @import("quicken_db.zig");
const dates = @import("dates.zig");

pub const Connection = quicken_db.Connection;

pub const Result = enum { ok, failed };

const Handler = *const fn (conn: *Connection, arena: Allocator, args: *Args) anyerror![]const u8;

pub const Tool = struct {
    name: []const u8,
    description: []const u8,
    /// JSON Schema for the arguments object.
    input_schema: []const u8,
    handler: Handler,
};

pub const all = [_]Tool{
    @import("tools/list_accounts.zig").tool,
    @import("tools/list_categories.zig").tool,
    @import("tools/query_transactions.zig").tool,
    @import("tools/spending_by_category.zig").tool,
    @import("tools/cash_flow.zig").tool,
    @import("tools/spending_over_time.zig").tool,
    @import("tools/search_payees.zig").tool,
    @import("tools/list_portfolio.zig").tool,
    @import("tools/list_renaming_rules.zig").tool,
    @import("tools/list_quickfill_rules.zig").tool,
    @import("tools/list_budgets.zig").tool,
    @import("tools/budget_vs_actual.zig").tool,
};

/// Runs the named tool. Its JSON result, or an error message, goes to `out`;
/// returns null for an unknown tool.
pub fn call(conn: *Connection, arena: Allocator, name: []const u8, arguments: ?json.Value, out: *Writer) !?Result {
    const tool = find(name) orelse return null;
    var args: Args = .{ .arena = arena, .map = if (arguments) |a| switch (a) {
        .object => |o| o,
        else => null,
    } else null };
    const text = run(tool, conn, arena, &args) catch |err| {
        try out.writeAll("Error: ");
        switch (err) {
            error.InvalidArgument => try out.writeAll(args.problem),
            error.NoDatabaseConfigured => try out.writeAll("no Quicken file is configured. Set QUICKEN_DB_PATH (or pass --db) to your .quicken file."),
            error.DatabaseNotFound => try out.writeAll("the configured Quicken file was not found. Check QUICKEN_DB_PATH."),
            error.DatabaseUnreadable => try out.writeAll("the configured Quicken file could not be opened."),
            error.QuickenNotRunning => try out.writeAll("the Quicken data is locked. Open this file in Quicken for Mac, then try again."),
            error.DatabaseBusy, error.SqliteBusy => try out.writeAll("Quicken is saving its data right now. Try again in a moment."),
            else => {
                std.log.err("tool {s} failed: {t}", .{ name, err });
                try out.print("{s} failed: {t}", .{ name, err });
            },
        }
        return .failed;
    };
    try out.writeAll(text);
    return .ok;
}

fn run(tool: *const Tool, conn: *Connection, arena: Allocator, args: *Args) ![]const u8 {
    try args.rejectUnknown(tool.input_schema);
    return tool.handler(conn, arena, args);
}

pub fn find(name: []const u8) ?*const Tool {
    for (&all) |*tool| {
        if (std.mem.eql(u8, tool.name, name)) return tool;
    }
    return null;
}

/// A recursive CTE over Quicken's category tree, for use after
/// `WITH RECURSIVE`: one row per category with its depth (1 for a top-level
/// category) and its path from the top, e.g. "Food & Dining > Groceries".
/// Categories nest several levels deep, so one look at the parent is not
/// enough to roll spending up or to filter by an ancestor.
pub const category_tree =
    \\tree(pk, depth, path) AS (
    \\  SELECT Z_PK, 1, ZNAME FROM ZTAG
    \\  WHERE ZPARENTCATEGORY IS NULL
    \\    AND Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  UNION ALL
    \\  SELECT c.Z_PK, tree.depth + 1, tree.path || ' > ' || c.ZNAME
    \\  FROM ZTAG c JOIN tree ON c.ZPARENTCATEGORY = tree.pk
    \\  WHERE tree.depth < 32
    \\)
;

/// A CTE for use after `category_tree`: pairs every category with itself
/// and each of its ancestors.
pub const category_ancestors =
    \\anc(pk, anc_pk) AS (
    \\  SELECT pk, pk FROM tree
    \\  UNION ALL
    \\  SELECT anc.pk, z.ZPARENTCATEGORY FROM anc JOIN ZTAG z ON z.Z_PK = anc.anc_pk
    \\  WHERE z.ZPARENTCATEGORY IS NOT NULL
    \\)
;

/// The WHERE condition that picks the accounts a sum counts, given the
/// parameters that hold `account_types` and `account_names`. Names win; with
/// neither, it is the accounts Quicken itself uses in reports and budgets,
/// whatever their type: not its separate accounts, and not an investment
/// account that tracks only holdings (ZSIMPLEINVESTING). Expects the alias `a` (ZACCOUNT).
pub fn countedAccounts(comptime types: []const u8, comptime names: []const u8) []const u8 {
    return "CASE WHEN " ++ names ++ " IS NOT NULL THEN a.ZNAME IN (SELECT value FROM json_each(" ++ names ++ "))\n" ++
        "  WHEN " ++ types ++ " IS NULL THEN COALESCE(a.ZUSEDINREPORTS, 1) <> 0 AND COALESCE(a.ZSIMPLEINVESTING, 0) = 0\n" ++
        "  ELSE UPPER(a.ZTYPENAME) IN (SELECT UPPER(value) FROM json_each(" ++ types ++ ")) END";
}

/// The WHERE conditions that decide whether a split is real money in or out,
/// shared by every tool that sums so that their totals agree. Expects the
/// aliases `t` (ZTRANSACTION), `s` (the split) and `cat` (the split's
/// category, left-joined), and the `category_ancestors` CTE.
pub const counted_money =
    \\t.ZTARGETACCOUNT IS NULL
    \\    AND t.ZSENDACCOUNT IS NULL
    \\    AND NULLIF(TRIM(s.ZTRANSFER), '') IS NULL
    \\    AND COALESCE(t.ZEXCLUDEFROMREPORTS, 0) = 0
    \\    AND t.Z_ENT IS NOT (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'SmartCashFlowTransaction')
    \\    -- Quicken's built-in Transfer group (card payments) and Adjustment move money
    \\    -- between accounts or fix balances; nothing beneath them is spending or income.
    \\    AND NOT EXISTS (
    \\      SELECT 1 FROM anc JOIN ZTAG z ON z.Z_PK = anc.anc_pk
    \\      WHERE anc.pk = cat.Z_PK AND z.ZTYPE = 0 AND z.ZINTERNALNAME IN ('Transfer', 'Adjustment'))
    \\    -- Type 0 is neither income nor expense. Besides those two groups it holds share
    \\    -- movements (Buy, Sell, Short Sell); of type 0, only Uncategorized counts.
    \\    AND NOT (COALESCE(cat.ZTYPE, -1) = 0 AND cat.ZINTERNALNAME IS NOT 'Uncategorized')
;

/// Whether a counted split is spending. The category decides, as in Quicken's
/// reports: on an expense category (ZTYPE 1, or 3 for a business) money back is
/// a refund, and on an income category (2, or 4) money out lowers income. With
/// neither, money out is spending. Every other counted split is income.
pub const is_spending = "(COALESCE(cat.ZTYPE, -1) IN (1, 3) OR (s.ZAMOUNT < 0 AND COALESCE(cat.ZTYPE, -1) NOT IN (2, 4)))";

/// Whether a split has no category: none at all, or Quicken's built-in
/// Uncategorized. Same aliases as `counted_money`.
pub const is_uncategorized = "(cat.Z_PK IS NULL OR (cat.ZTYPE = 0 AND cat.ZINTERNALNAME = 'Uncategorized'))";

/// Runs `sql` and returns its single JSON text result. Every tool query
/// ends in json_group_array, which yields "[]" rather than no row.
pub fn queryJson(conn: *Connection, arena: Allocator, sql: []const u8, params: []const @import("sqlite.zig").Param) ![]const u8 {
    const db = try conn.get();
    return try db.queryText(arena, sql, params) orelse "[]";
}

/// Typed, forgiving access to tool arguments (from tp-things3-mcp).
pub const Args = struct {
    arena: Allocator,
    map: ?json.ObjectMap,
    problem: []const u8 = "",

    fn get(a: *Args, name: []const u8) ?json.Value {
        const map = a.map orelse return null;
        const v = map.get(name) orelse return null;
        return if (v == .null) null else v;
    }

    pub fn fail(a: *Args, comptime fmt: []const u8, args: anytype) error{ InvalidArgument, OutOfMemory } {
        a.problem = try a.arena.print(fmt, args);
        return error.InvalidArgument;
    }

    /// Fails on an argument the tool's schema does not name. A misspelled
    /// filter that was silently dropped would return everything and look
    /// like a filtered result.
    fn rejectUnknown(a: *Args, input_schema: []const u8) !void {
        const map = a.map orelse return;
        const schema = try json.parseFromSliceLeaky(json.Value, a.arena, input_schema, .{});
        const known = schema.object.get("properties").?.object;
        var it = map.iterator();
        while (it.next()) |entry| {
            if (known.contains(entry.key_ptr.*)) continue;
            const names = try std.mem.join(a.arena, ", ", known.keys());
            return a.fail("unknown argument '{s}'. Valid arguments: {s}", .{ entry.key_ptr.*, names });
        }
    }

    pub fn string(a: *Args, name: []const u8) !?[]const u8 {
        const v = a.get(name) orelse return null;
        return switch (v) {
            .string => |s| if (s.len == 0) null else s,
            else => a.fail("'{s}' must be a string", .{name}),
        };
    }

    /// A label such as a check number, which a client may send as a number.
    pub fn stringOrInteger(a: *Args, name: []const u8) !?[]const u8 {
        const v = a.get(name) orelse return null;
        return switch (v) {
            .string => |s| if (std.mem.trim(u8, s, " ").len == 0) null else std.mem.trim(u8, s, " "),
            .integer => |i| try a.arena.print("{d}", .{i}),
            else => a.fail("'{s}' must be a string", .{name}),
        };
    }

    pub fn boolean(a: *Args, name: []const u8) !?bool {
        const v = a.get(name) orelse return null;
        switch (v) {
            .bool => |b| return b,
            .string => |s| {
                const word = std.mem.trim(u8, s, " ");
                if (word.len == 0) return null;
                if (std.ascii.eqlIgnoreCase(word, "true")) return true;
                if (std.ascii.eqlIgnoreCase(word, "false")) return false;
            },
            else => {},
        }
        return a.fail("'{s}' must be true or false", .{name});
    }

    pub fn int(a: *Args, name: []const u8, default: i64) !i64 {
        const v = a.get(name) orelse return default;
        return switch (v) {
            .integer => |i| i,
            // The range check comes first: converting a float outside i64 is
            // a panic, and one bad argument must not take the server down.
            .float => |f| if (f >= -0x1p63 and f < 0x1p63 and @round(f) == f) @trunc(f) else a.fail("'{s}' must be an integer", .{name}),
            .string => |s| std.fmt.parseInt(i64, std.mem.trim(u8, s, " "), 10) catch a.fail("'{s}' must be an integer", .{name}),
            else => a.fail("'{s}' must be an integer", .{name}),
        };
    }

    pub fn number(a: *Args, name: []const u8) !?f64 {
        const v = a.get(name) orelse return null;
        const n: f64 = switch (v) {
            .integer => |i| @floatFromInt(i),
            .float => |f| f,
            .string => |s| if (s.len == 0) return null else std.fmt.parseFloat(f64, std.mem.trim(u8, s, " ")) catch
                return a.fail("'{s}' must be a number", .{name}),
            else => return a.fail("'{s}' must be a number", .{name}),
        };
        // parseFloat accepts "nan" and "inf". SQLite binds NaN as NULL, which
        // would switch the filter off without a word.
        if (!std.math.isFinite(n)) return a.fail("'{s}' must be a number", .{name});
        return n;
    }

    /// Accepts an array of strings, a JSON-encoded array, or a
    /// comma-separated string.
    pub fn stringList(a: *Args, name: []const u8) !?[]const []const u8 {
        var v = a.get(name) orelse return null;
        if (v == .string) {
            const s = std.mem.trim(u8, v.string, " ");
            if (std.mem.startsWith(u8, s, "[")) {
                v = json.parseFromSliceLeaky(json.Value, a.arena, s, .{}) catch
                    return a.fail("'{s}' is not a valid JSON array", .{name});
            } else {
                var list: std.ArrayList([]const u8) = .empty;
                var it = std.mem.splitScalar(u8, s, ',');
                while (it.next()) |part| {
                    const item = std.mem.trim(u8, part, " ");
                    if (item.len > 0) try list.append(a.arena, item);
                }
                return if (list.items.len == 0) null else list.items;
            }
        }
        const array = switch (v) {
            .array => |arr| arr,
            else => return a.fail("'{s}' must be an array of strings", .{name}),
        };
        if (array.items.len == 0) return null;
        const list = try a.arena.alloc([]const u8, array.items.len);
        for (array.items, list) |item, *slot| {
            slot.* = switch (item) {
                .string => |s| s,
                else => return a.fail("'{s}' must be an array of strings", .{name}),
            };
        }
        return list;
    }

    /// A list argument as a JSON array text, for binding to json_each(?).
    pub fn jsonList(a: *Args, name: []const u8) !?[]const u8 {
        const list = try a.stringList(name) orelse return null;
        return try json.Stringify.valueAlloc(a.arena, list, .{});
    }

    pub fn date(a: *Args, name: []const u8) !?dates.Date {
        const s = try a.string(name) orelse return null;
        return dates.Date.parse(s) orelse a.fail("'{s}' must be a date in YYYY-MM-DD format, got '{s}'", .{ name, s });
    }

    pub fn requiredDate(a: *Args, name: []const u8) !dates.Date {
        return try a.date(name) orelse a.fail("'{s}' is required (YYYY-MM-DD)", .{name});
    }

    /// A required calendar month, as the date of its first day.
    pub fn requiredMonth(a: *Args, name: []const u8) !dates.Date {
        const s = try a.string(name) orelse return a.fail("'{s}' is required (YYYY-MM)", .{name});
        const first = try a.arena.print("{s}-01", .{s});
        return dates.Date.parse(first) orelse a.fail("'{s}' must be a month in YYYY-MM format, got '{s}'", .{ name, s });
    }

    /// One of the enum's tag names, or null when absent.
    pub fn choice(a: *Args, comptime E: type, name: []const u8) !?E {
        const s = try a.string(name) orelse return null;
        return std.meta.stringToEnum(E, s) orelse {
            const names = comptime blk: {
                var text: []const u8 = "";
                for (@typeInfo(E).@"enum".field_names, 0..) |field, i| {
                    text = text ++ (if (i == 0) "" else ", ") ++ field;
                }
                break :blk text;
            };
            return a.fail("'{s}' must be one of: " ++ names ++ "; got '{s}'", .{ name, s });
        };
    }
};

// ---------------------------------------------------------------------------
// Shared by the tool tests.

const fixture = @import("fixture.zig");

pub const TestRun = struct {
    bundle: fixture.TempBundle,
    conn: Connection,
    arena_state: std.heap.ArenaAllocator,

    pub fn init(kind: fixture.Kind) !*TestRun {
        const gpa = std.testing.allocator;
        const t = try gpa.create(TestRun);
        errdefer gpa.destroy(t);
        t.bundle = try fixture.TempBundle.create(gpa, kind);
        t.conn = .{ .io = std.testing.io, .gpa = gpa, .configured_path = t.bundle.bundle_path };
        t.arena_state = .init(gpa);
        return t;
    }

    pub fn deinit(t: *TestRun) void {
        const gpa = std.testing.allocator;
        t.arena_state.deinit();
        t.conn.deinit();
        t.bundle.deinit(gpa);
        gpa.destroy(t);
    }

    /// Edits the fixture database, for a case it does not hold.
    pub fn change(t: *TestRun, sql: [:0]const u8) !void {
        const db = try @import("sqlite.zig").Db.open(t.bundle.data_path, .read_write_create);
        defer db.close();
        try db.exec(sql);
    }

    /// Calls `tool` with `arguments` (a JSON object literal) and returns the
    /// text written, plus whether it failed.
    pub fn invoke(t: *TestRun, tool: []const u8, arguments: []const u8) !struct { Result, []const u8 } {
        const arena = t.arena_state.allocator();
        const args = try json.parseFromSliceLeaky(json.Value, arena, arguments, .{});
        var out: Writer.Allocating = .init(arena);
        const result = (try call(&t.conn, arena, tool, args, &out.writer)).?;
        return .{ result, out.written() };
    }

    /// Calls a tool that must succeed and parses its JSON array result.
    pub fn rows(t: *TestRun, tool: []const u8, arguments: []const u8) ![]const json.Value {
        const result, const text = try t.invoke(tool, arguments);
        if (result != .ok) {
            std.debug.print("{s} failed: {s}\n", .{ tool, text });
            return error.TestUnexpectedResult;
        }
        const parsed = try json.parseFromSliceLeaky(json.Value, t.arena_state.allocator(), text, .{});
        return parsed.array.items;
    }
};

pub fn expectField(row: json.Value, name: []const u8, expected: anytype) !void {
    const v = row.object.get(name) orelse return error.TestExpectedField;
    switch (@TypeOf(expected)) {
        @TypeOf(null) => try std.testing.expect(v == .null),
        bool => try std.testing.expectEqual(expected, v.bool),
        comptime_int => try std.testing.expectEqual(@as(i64, expected), v.integer),
        comptime_float => {
            const actual: f64 = switch (v) {
                .float => |f| f,
                .integer => |i| @floatFromInt(i),
                else => return error.TestUnexpectedType,
            };
            try std.testing.expectApproxEqAbs(@as(f64, expected), actual, 0.0001);
        },
        else => try std.testing.expectEqualStrings(expected, v.string),
    }
}

test "every input schema is valid JSON" {
    for (all) |tool| {
        const parsed = json.parseFromSlice(json.Value, std.testing.allocator, tool.input_schema, .{}) catch |err| {
            std.debug.print("bad schema for {s}\n", .{tool.name});
            return err;
        };
        parsed.deinit();
    }
}

test "argument errors are reported before the database is touched" {
    var conn: Connection = .{ .io = std.testing.io, .gpa = std.testing.allocator, .configured_path = null };
    defer conn.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: Writer.Allocating = .init(arena);

    const args = try json.parseFromSliceLeaky(json.Value, arena, "{\"start_date\":\"2024-13-01\"}", .{});
    try std.testing.expectEqual(Result.failed, (try call(&conn, arena, "query_transactions", args, &out.writer)).?);
    try std.testing.expectEqualStrings("Error: 'start_date' must be a date in YYYY-MM-DD format, got '2024-13-01'", out.written());
}

test "amounts that are not finite numbers are argument errors" {
    var conn: Connection = .{ .io = std.testing.io, .gpa = std.testing.allocator, .configured_path = null };
    defer conn.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    for ([_][]const u8{ "\"nan\"", "\"inf\"", "\"-Infinity\"", "\"abc\"" }) |value| {
        var out: Writer.Allocating = .init(arena);
        const raw = try arena.print("{{\"min_amount\":{s}}}", .{value});
        const args = try json.parseFromSliceLeaky(json.Value, arena, raw, .{});
        try std.testing.expectEqual(Result.failed, (try call(&conn, arena, "query_transactions", args, &out.writer)).?);
        try std.testing.expectEqualStrings("Error: 'min_amount' must be a number", out.written());
    }
}

test "numbers too large for an integer are argument errors, not crashes" {
    var conn: Connection = .{ .io = std.testing.io, .gpa = std.testing.allocator, .configured_path = null };
    defer conn.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    for ([_][]const u8{ "{\"limit\":1e300}", "{\"limit\":-1e300}", "{\"limit\":9.3e18}" }) |raw| {
        var out: Writer.Allocating = .init(arena);
        const args = try json.parseFromSliceLeaky(json.Value, arena, raw, .{});
        try std.testing.expectEqual(Result.failed, (try call(&conn, arena, "query_transactions", args, &out.writer)).?);
        try std.testing.expectEqualStrings("Error: 'limit' must be an integer", out.written());
    }
}

test "unknown argument names are rejected, with the valid ones listed" {
    var conn: Connection = .{ .io = std.testing.io, .gpa = std.testing.allocator, .configured_path = null };
    defer conn.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: Writer.Allocating = .init(arena);

    // A dropped filter would return everything and look like a filtered result.
    const args = try json.parseFromSliceLeaky(json.Value, arena, "{\"payee\":\"Costco\",\"limit\":5}", .{});
    try std.testing.expectEqual(Result.failed, (try call(&conn, arena, "query_transactions", args, &out.writer)).?);
    try std.testing.expectEqualStrings("Error: unknown argument 'payee'. Valid arguments: start_date, end_date, account_types, " ++
        "account_names, min_amount, max_amount, payee_search, category, text, reconcile_status, check_number, is_transfer, limit", out.written());

    var none: Writer.Allocating = .init(arena);
    const empty = try json.parseFromSliceLeaky(json.Value, arena, "{\"x\":1}", .{});
    try std.testing.expectEqual(Result.failed, (try call(&conn, arena, "list_accounts", empty, &none.writer)).?);
    try std.testing.expectEqualStrings("Error: unknown argument 'x'. Valid arguments: account_type", none.written());
}

test "connection problems become readable tool errors" {
    var conn: Connection = .{ .io = std.testing.io, .gpa = std.testing.allocator, .configured_path = null };
    defer conn.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var out: Writer.Allocating = .init(arena_state.allocator());
    try std.testing.expectEqual(Result.failed, (try call(&conn, arena_state.allocator(), "list_accounts", null, &out.writer)).?);
    try std.testing.expect(std.mem.startsWith(u8, out.written(), "Error: no Quicken file is configured."));

    var t = try TestRun.init(.locked_stub);
    defer t.deinit();
    const result, const text = try t.invoke("list_accounts", "{}");
    try std.testing.expectEqual(Result.failed, result);
    try std.testing.expect(std.mem.startsWith(u8, text, "Error: the Quicken data is locked."));
}

test "a query that meets a write in progress asks to try again" {
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    var t = try TestRun.init(.unlocked);
    defer t.deinit();
    t.conn.busy_timeout_ms = 0;
    _ = try t.rows("list_accounts", "{}");

    const writer = try @import("sqlite.zig").Db.open(t.bundle.data_path, .read_write_create);
    defer writer.close();
    try writer.exec("BEGIN EXCLUSIVE");
    const result, const text = try t.invoke("list_accounts", "{}");
    try std.testing.expectEqual(Result.failed, result);
    try std.testing.expectEqualStrings("Error: Quicken is saving its data right now. Try again in a moment.", text);
    try writer.exec("COMMIT");
    _ = try t.rows("list_accounts", "{}");
}

test "unknown tools return null" {
    var conn: Connection = .{ .io = std.testing.io, .gpa = std.testing.allocator, .configured_path = null };
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try std.testing.expectEqual(@as(?Result, null), try call(&conn, std.testing.allocator, "nope", null, &out.writer));
}

test {
    _ = @import("tools/list_accounts.zig");
    _ = @import("tools/list_categories.zig");
    _ = @import("tools/query_transactions.zig");
    _ = @import("tools/spending_by_category.zig");
    _ = @import("tools/cash_flow.zig");
    _ = @import("tools/spending_over_time.zig");
    _ = @import("tools/search_payees.zig");
    _ = @import("tools/list_portfolio.zig");
    _ = @import("tools/list_renaming_rules.zig");
    _ = @import("tools/list_quickfill_rules.zig");
    _ = @import("tools/list_budgets.zig");
    _ = @import("tools/budget_vs_actual.zig");
}

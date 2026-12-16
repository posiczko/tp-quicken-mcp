//! Audit log of tool calls (ADR 0002), as in tp-imap-mcp (its ADR 0023) and
//! ported from tp-things3-mcp's src/audit.zig: one JSON line per call with
//! the tool, arguments, outcome and duration. Every tool here only reads, so
//! a result is logged as its size and row count, never its content: no
//! balances, payees or amounts reach the log. Writing is best effort: a log
//! problem never fails a tool call.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const Stringify = std.json.Stringify;

const log = std.log.scoped(.audit);

/// Directory under $XDG_STATE_HOME (or $HOME/.local/state).
pub const app_dir = "tp-quicken-mcp";
pub const enable_var = "TP_QUICKEN_MCP_AUDIT";
pub const file_var = "TP_QUICKEN_MCP_AUDIT_FILE";

/// Rotate when the log reaches this size; audit.log.1 and audit.log.2 are kept.
pub const max_bytes = 10 * 1024 * 1024;
pub const keep = 2;
/// Arrays longer than this are logged as {"count", "first"}.
pub const array_preview = 10;
/// Strings longer than this are cut (notes, results, error messages).
pub const string_max = 512;

pub const Outcome = union(enum) {
    /// The tool's JSON result.
    ok: []const u8,
    invalid_params: []const u8,
    tool_error: []const u8,
};

pub const ConfigError = error{ InvalidConfig, OutOfMemory };

/// The audit log path: TP_QUICKEN_MCP_AUDIT_FILE, else
/// `$XDG_STATE_HOME/tp-quicken-mcp/audit.log`, else
/// `$HOME/.local/state/tp-quicken-mcp/audit.log`. Null when TP_QUICKEN_MCP_AUDIT
/// disables it or neither variable is usable. Invalid values are described
/// in `diag`.
pub fn path(arena: Allocator, env: *const std.process.Environ.Map, diag: *std.Io.Writer) ConfigError!?[:0]const u8 {
    if (nonEmpty(env, enable_var)) |v| {
        const truthy = [_][]const u8{ "1", "true", "yes" };
        const falsy = [_][]const u8{ "0", "false", "no" };
        var known = false;
        for (truthy) |t| known = known or std.ascii.eqlIgnoreCase(v, t);
        for (falsy) |f| if (std.ascii.eqlIgnoreCase(v, f)) return null;
        if (!known) return fail(diag, "{s} must be one of 1/true/yes/0/false/no", .{enable_var});
    }
    if (nonEmpty(env, file_var)) |p| {
        if (!std.fs.path.isAbsolute(p)) return fail(diag, "{s} must be an absolute path", .{file_var});
        return try arena.dupeSentinel(u8, p, 0);
    }
    // The XDG spec says relative values are invalid and must be ignored.
    const dir = if (nonEmpty(env, "XDG_STATE_HOME")) |x| if (std.fs.path.isAbsolute(x))
        try std.fs.path.join(arena, &.{ x, app_dir })
    else
        null else null;
    const state = dir orelse if (nonEmpty(env, "HOME")) |h|
        try std.fs.path.join(arena, &.{ h, ".local/state", app_dir })
    else
        return null;
    return try std.fs.path.joinZ(arena, &.{ state, "audit.log" });
}

fn nonEmpty(env: *const std.process.Environ.Map, key: []const u8) ?[]const u8 {
    const v = env.get(key) orelse return null;
    return if (v.len == 0) null else v;
}

fn fail(diag: *std.Io.Writer, comptime fmt: []const u8, args: anytype) ConfigError {
    diag.print(fmt, args) catch {};
    return error.InvalidConfig;
}

/// Creates `dir` and its missing parents with mode 0700, as the XDG spec
/// asks for state directories.
pub fn makePath(gpa: Allocator, dir: []const u8) !void {
    const z = try gpa.dupeSentinel(u8, dir, 0);
    defer gpa.free(z);
    var i: usize = 1;
    while (i <= z.len) : (i += 1) {
        if (i < z.len and z[i] != '/') continue;
        const saved = z[i];
        z[i] = 0;
        defer z[i] = saved;
        if (std.c.mkdir(z[0..i :0], 0o700) != 0) switch (std.c.errno(-1)) {
            .EXIST => {},
            else => |e| {
                log.warn("cannot create {s}: {t}", .{ z[0..i], e });
                return error.StateDirUnavailable;
            },
        };
    }
}

/// `v` with long arrays replaced by {"count", "first"} and long strings cut.
fn summarize(arena: Allocator, v: Value) Allocator.Error!Value {
    switch (v) {
        .string => |s| return .{ .string = try cut(arena, s) },
        .array => |a| {
            const n = @min(a.items.len, array_preview);
            var first: std.json.Array = .init(arena);
            for (a.items[0..n]) |item| try first.append(try summarize(arena, item));
            if (a.items.len <= array_preview) return .{ .array = first };
            var o: ObjectMap = .empty;
            try o.put(arena, "count", .{ .integer = @intCast(a.items.len) });
            try o.put(arena, "first", .{ .array = first });
            return .{ .object = o };
        },
        .object => |obj| {
            var o: ObjectMap = .empty;
            var it = obj.iterator();
            while (it.next()) |e| try o.put(arena, e.key_ptr.*, try summarize(arena, e.value_ptr.*));
            return .{ .object = o };
        },
        else => return v,
    }
}

fn cut(arena: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (s.len <= string_max) return s;
    var end: usize = string_max;
    while (end > 0 and (s[end] & 0xC0) == 0x80) end -= 1; // UTF-8 boundary
    return try arena.print("{s}… [{d} bytes]", .{ s[0..end], s.len });
}

/// The result as logged: its size and its number of rows (as tp-imap-mcp
/// logs reads). The rows are a JSON array, or the `transactions`, `payees` or
/// `rules` array of a result object.
fn loggedResult(arena: Allocator, result: []const u8) Allocator.Error!Value {
    var o: ObjectMap = .empty;
    try o.put(arena, "bytes", .{ .integer = @intCast(result.len) });
    const parsed: ?Value = std.json.parseFromSliceLeaky(Value, arena, result, .{}) catch null;
    const rows: ?Value = if (parsed) |p| switch (p) {
        .array => p,
        .object => |obj| obj.get("transactions") orelse obj.get("payees") orelse obj.get("rules") orelse obj.get("categories"),
        else => null,
    } else null;
    if (rows) |r| if (r == .array) try o.put(arena, "items", .{ .integer = @intCast(r.array.items.len) });
    return .{ .object = o };
}

/// "2026-10-08T22:41:07Z" for Unix time `secs`.
fn rfc3339(arena: Allocator, secs: i64) Allocator.Error![]const u8 {
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(secs, 0)) };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    return arena.print("{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        yd.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
    });
}

/// One log line (no trailing newline) for a tools/call.
pub fn entry(arena: Allocator, unix_secs: i64, ms: i64, tool: []const u8, args: ?Value, outcome: Outcome) Allocator.Error![]const u8 {
    const kind, const message, const result = switch (outcome) {
        .ok => |r| .{ "ok", null, try loggedResult(arena, r) },
        .invalid_params => |m| .{ "invalid_params", try cut(arena, m), null },
        .tool_error => |m| .{ "tool_error", try cut(arena, m), null },
    };
    return Stringify.valueAlloc(arena, .{
        .ts = try rfc3339(arena, unix_secs),
        .tool = tool,
        .args = if (args) |a| try summarize(arena, a) else .null,
        .outcome = kind,
        .message = message,
        .result = result,
        .ms = ms,
    }, .{ .emit_null_optional_fields = false });
}

/// Appends lines to the audit file, rotating at `max_bytes`. Best effort:
/// the first failure is reported once (std.log, to stderr) and later ones
/// are silent.
pub const Log = struct {
    path: [:0]const u8,
    warned: bool = false,

    pub fn append(self: *Log, line: []const u8) void {
        self.rotateIfFull();
        const fd = std.c.open(self.path, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, @as(std.c.mode_t, 0o600));
        if (fd < 0) return self.warn("cannot open");
        defer _ = std.c.close(fd);
        if (!writeAll(fd, line) or !writeAll(fd, "\n")) self.warn("cannot write");
    }

    fn rotateIfFull(self: *Log) void {
        const fd = std.c.open(self.path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, @as(std.c.mode_t, 0));
        if (fd < 0) return;
        const size = std.c.lseek(fd, 0, std.c.SEEK.END);
        _ = std.c.close(fd);
        if (size < max_bytes) return;
        var from_buf: [std.fs.max_path_bytes]u8 = undefined;
        var to_buf: [std.fs.max_path_bytes]u8 = undefined;
        var i: usize = keep;
        while (i > 0) : (i -= 1) {
            const to = std.mem.printSentinel(&to_buf, "{s}.{d}", .{ self.path, i }, 0) catch return;
            const from = if (i == 1) self.path else std.mem.printSentinel(&from_buf, "{s}.{d}", .{ self.path, i - 1 }, 0) catch return;
            _ = std.c.rename(from, to); // missing older files are fine
        }
    }

    fn warn(self: *Log, what: []const u8) void {
        if (self.warned) return;
        self.warned = true;
        log.warn("audit log {s}: {s} it; tool calls continue unlogged", .{ self.path, what });
    }
};

fn writeAll(fd: std.c.fd_t, bytes: []const u8) bool {
    var rest = bytes;
    while (rest.len > 0) {
        const n = std.c.write(fd, rest.ptr, rest.len);
        if (n <= 0) return false;
        rest = rest[@intCast(n)..];
    }
    return true;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

fn parseArgs(arena: Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{});
}

test "the logged item count covers every result shape" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const payees = try loggedResult(a, "{\"total_rows\":9,\"truncated\":true,\"payees\":[{},{}]}");
    try std.testing.expectEqual(@as(i64, 2), payees.object.get("items").?.integer);
    const rules = try loggedResult(a, "{\"total_rows\":3,\"truncated\":false,\"rules\":[{},{},{}]}");
    try std.testing.expectEqual(@as(i64, 3), rules.object.get("items").?.integer);
    const budget = try loggedResult(a, "{\"budget\":\"B\",\"total\":{},\"categories\":[{}]}");
    try std.testing.expectEqual(@as(i64, 1), budget.object.get("items").?.integer);
}

test "entry: a read logs only the result's size and row count, never its content" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const args = try parseArgs(a, "{\"account_type\":\"CHECKING\"}");
    const rows = "[{\"name\":\"Everyday Checking\",\"institution_balance\":1234.56},{\"name\":\"Joint\"}]";
    const line = try entry(a, 1791499267, 38, "list_accounts", args, .{ .ok = rows });
    try testing.expectEqualStrings(
        "{\"ts\":\"2026-10-08T22:41:07Z\",\"tool\":\"list_accounts\",\"args\":{\"account_type\":\"CHECKING\"}," ++
            "\"outcome\":\"ok\",\"result\":{\"bytes\":77,\"items\":2},\"ms\":38}",
        line,
    );
    try testing.expect(std.mem.find(u8, line, "1234.56") == null);
}

test "entry: long arrays and strings in arguments are summarized" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    var names: std.ArrayList(u8) = .empty;
    try names.appendSlice(a, "{\"account_names\":[");
    for (1..13) |i| try names.print(a, "{s}\"A{d}\"", .{ if (i > 1) "," else "", i });
    try names.appendSlice(a, "]}");
    const m = try entry(a, 0, 1, "query_transactions", try parseArgs(a, names.items), .{ .ok = "[]" });
    try testing.expect(std.mem.find(u8, m, "\"account_names\":{\"count\":12,\"first\":[\"A1\",\"A2\",\"A3\",\"A4\",\"A5\",\"A6\",\"A7\",\"A8\",\"A9\",\"A10\"]}") != null);
    try testing.expect(std.mem.find(u8, m, "\"result\":{\"bytes\":2,\"items\":0}") != null);

    // query_transactions answers with an object; its rows are still counted,
    // and its totals never reach the log.
    const q = try entry(a, 0, 1, "query_transactions", null, .{ .ok = "{\"total_rows\":9,\"totals\":[{\"amount\":-12.5}],\"transactions\":[{},{}]}" });
    try testing.expect(std.mem.find(u8, q, "\"items\":2}") != null);
    try testing.expect(std.mem.find(u8, q, "12.5") == null);

    const long: [600]u8 = @splat('x');
    const text = try std.mem.concat(a, u8, &.{ "{\"text\":\"", &long, "\"}" });
    const s = try entry(a, 0, 1, "query_transactions", try parseArgs(a, text), .{ .ok = "[]" });
    try testing.expect(std.mem.find(u8, s, "… [600 bytes]") != null);
}

test "entry: errors carry their message and no result" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const line = try entry(a, 0, 3, "spending_by_category", null, .{ .tool_error = "Error: 'start_date' is required (YYYY-MM-DD)" });
    try testing.expectEqualStrings(
        "{\"ts\":\"1970-01-01T00:00:00Z\",\"tool\":\"spending_by_category\",\"args\":null,\"outcome\":\"tool_error\",\"message\":\"Error: 'start_date' is required (YYYY-MM-DD)\",\"ms\":3}",
        line,
    );
}

fn pathFrom(arena: Allocator, vars: []const [2][]const u8) ConfigError!?[:0]const u8 {
    var env: std.process.Environ.Map = .init(arena);
    for (vars) |kv| try env.put(kv[0], kv[1]);
    var buf: [256]u8 = undefined;
    var diag: std.Io.Writer = .fixed(&buf);
    return path(arena, &env, &diag);
}

test "path: XDG state directory, HOME fallback, file override, disable switch" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    try testing.expectEqualStrings("/home/me/.local/state/tp-quicken-mcp/audit.log", (try pathFrom(a, &.{.{ "HOME", "/home/me" }})).?);
    try testing.expectEqualStrings("/x/state/tp-quicken-mcp/audit.log", (try pathFrom(a, &.{ .{ "XDG_STATE_HOME", "/x/state" }, .{ "HOME", "/home/me" } })).?);
    // A relative XDG_STATE_HOME is ignored, per the spec.
    try testing.expectEqualStrings("/home/me/.local/state/tp-quicken-mcp/audit.log", (try pathFrom(a, &.{ .{ "XDG_STATE_HOME", "state" }, .{ "HOME", "/home/me" } })).?);
    try testing.expectEqualStrings("/var/log/quicken.jsonl", (try pathFrom(a, &.{ .{ file_var, "/var/log/quicken.jsonl" }, .{ "HOME", "/home/me" } })).?);
    try testing.expect(try pathFrom(a, &.{ .{ enable_var, "0" }, .{ "HOME", "/home/me" } }) == null);
    try testing.expect(try pathFrom(a, &.{}) == null);

    try testing.expectError(error.InvalidConfig, pathFrom(a, &.{.{ file_var, "audit.log" }}));
    try testing.expectError(error.InvalidConfig, pathFrom(a, &.{.{ enable_var, "maybe" }}));
}

test "Log appends lines and rotates at max_bytes" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(testing.io, &dir_buf);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const file = try std.mem.printSentinel(&path_buf, "{s}/audit.log", .{dir_buf[0..dir_len]}, 0);

    var l: Log = .{ .path = file };
    l.append("one");
    l.append("two");
    const got = try tmp.dir.readFileAlloc(testing.io, "audit.log", testing.allocator, .limited(1024));
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("one\ntwo\n", got);

    // Grow past the limit, then the next append starts a new file.
    const fd = std.c.open(file, .{ .ACCMODE = .WRONLY, .APPEND = true }, @as(std.c.mode_t, 0));
    try testing.expect(fd >= 0);
    try testing.expectEqual(0, std.c.ftruncate(fd, max_bytes));
    _ = std.c.close(fd);
    l.append("three");
    const fresh = try tmp.dir.readFileAlloc(testing.io, "audit.log", testing.allocator, .limited(1024));
    defer testing.allocator.free(fresh);
    try testing.expectEqualStrings("three\n", fresh);
    const st = try tmp.dir.statFile(testing.io, "audit.log.1", .{});
    try testing.expectEqual(0o600, @backingInt(st.permissions) & 0o777);
}

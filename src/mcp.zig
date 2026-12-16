//! MCP over stdio: newline-delimited JSON-RPC 2.0 messages. Ported from
//! tp-things3-mcp's src/mcp.zig, audit log included (ADR 0002).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const json = std.json;
const tools = @import("tools.zig");
const audit = @import("audit.zig");

/// What requests are served with: the Quicken connection and, unless
/// disabled, the audit log.
pub const Context = struct {
    conn: *tools.Connection,
    audit: ?*audit.Log = null,
};

pub const server_name = "tp-quicken-mcp";
/// Keep in step with `.version` in build.zig.zon; build.zig checks it.
pub const server_version = "0.11.0";
const instructions = "Read-only access to Quicken for Mac data. Quicken must be running with the file open.";

/// Newest first. We answer with the client's version when we know it,
/// otherwise with our newest.
const protocol_versions = [_][]const u8{ "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };

const ErrorCode = enum(i32) {
    parse_error = -32700,
    invalid_request = -32600,
    method_not_found = -32601,
    invalid_params = -32602,
};

/// Handles one message and writes the response line, if any, to `out`.
/// Notifications get no response.
pub fn handleMessage(ctx: *Context, arena: Allocator, line: []const u8, out: *Writer) !void {
    const message = json.parseFromSliceLeaky(json.Value, arena, line, .{}) catch {
        return writeError(out, .null, .parse_error, "Parse error");
    };
    const object = switch (message) {
        .object => |o| o,
        else => return writeError(out, .null, .invalid_request, "Expected a JSON-RPC request object"),
    };
    const method = switch (object.get("method") orelse .null) {
        .string => |m| m,
        else => {
            // A response to a request we never sent; nothing to do.
            if (object.contains("result") or object.contains("error")) return;
            // Anything else is a broken request. Answer it, so that a client
            // waiting on this id is not left hanging.
            return writeError(out, object.get("id") orelse .null, .invalid_request, "Expected a string 'method'");
        },
    };
    const id = object.get("id") orelse {
        std.log.debug("notification: {s}", .{method});
        return;
    };
    const params = object.get("params");

    if (std.mem.eql(u8, method, "initialize")) return initialize(out, id, params);
    if (std.mem.eql(u8, method, "ping")) return writeEmptyResult(out, id);
    if (std.mem.eql(u8, method, "tools/list")) return listTools(out, id);
    if (std.mem.eql(u8, method, "tools/call")) return callTool(ctx, arena, out, id, params);
    return writeError(out, id, .method_not_found, "Method not found");
}

fn initialize(out: *Writer, id: json.Value, params: ?json.Value) !void {
    var version: []const u8 = protocol_versions[0];
    if (params) |p| if (p == .object) if (p.object.get("protocolVersion")) |v| if (v == .string) {
        for (protocol_versions) |known| {
            if (std.mem.eql(u8, known, v.string)) version = known;
        }
    };

    var s: json.Stringify = .{ .writer = out };
    try beginResult(&s, id);
    try s.write(.{
        .protocolVersion = version,
        .capabilities = .{ .tools = .{ .listChanged = false } },
        .serverInfo = .{ .name = server_name, .version = server_version },
        .instructions = instructions,
    });
    try endResult(&s);
}

fn listTools(out: *Writer, id: json.Value) !void {
    var s: json.Stringify = .{ .writer = out };
    try beginResult(&s, id);
    try s.beginObject();
    try s.objectField("tools");
    try s.beginArray();
    for (tools.all) |tool| {
        try s.beginObject();
        try s.objectField("name");
        try s.write(tool.name);
        try s.objectField("description");
        try s.write(tool.description);
        try s.objectField("inputSchema");
        // The schemas are JSON literals checked by a unit test. Their line
        // breaks fall between tokens and must be dropped: stdio messages are
        // newline-delimited.
        try s.beginWriteRaw();
        var lines = std.mem.splitScalar(u8, tool.input_schema, '\n');
        while (lines.next()) |part| try out.writeAll(part);
        s.endWriteRaw();
        try s.objectField("annotations");
        try s.write(.{ .readOnlyHint = true, .openWorldHint = false });
        try s.endObject();
    }
    try s.endArray();
    try s.endObject();
    try endResult(&s);
}

fn callTool(ctx: *Context, arena: Allocator, out: *Writer, id: json.Value, params: ?json.Value) !void {
    const p = switch (params orelse .null) {
        .object => |o| o,
        else => return writeError(out, id, .invalid_params, "tools/call requires params"),
    };
    const name = switch (p.get("name") orelse .null) {
        .string => |n| n,
        else => return writeError(out, id, .invalid_params, "tools/call requires a tool name"),
    };

    const arguments = p.get("arguments");
    const started: std.Io.Timestamp = .now(ctx.conn.io, .awake);
    var text: Writer.Allocating = .init(arena);
    const result = try tools.call(ctx.conn, arena, name, arguments, &text.writer) orelse {
        const msg = try arena.print("Unknown tool: {s}", .{name});
        try recordCall(ctx, arena, name, arguments, .{ .invalid_params = msg }, started);
        return writeError(out, id, .invalid_params, msg);
    };
    try recordCall(ctx, arena, name, arguments, switch (result) {
        .ok => .{ .ok = text.written() },
        .failed => .{ .tool_error = text.written() },
    }, started);

    var s: json.Stringify = .{ .writer = out };
    try beginResult(&s, id);
    try s.write(.{
        .content = &[_]struct { type: []const u8, text: []const u8 }{.{ .type = "text", .text = text.written() }},
        .isError = result == .failed,
    });
    try endResult(&s);
}

/// Appends one audit line for a tools/call (ADR 0002); never fails the call.
fn recordCall(ctx: *Context, arena: Allocator, tool: []const u8, arguments: ?json.Value, outcome: audit.Outcome, started: std.Io.Timestamp) Allocator.Error!void {
    const audit_log = ctx.audit orelse return;
    const io = ctx.conn.io;
    const ms = started.durationTo(.now(io, .awake)).toMilliseconds();
    const now = std.Io.Timestamp.now(io, .real).toSeconds();
    audit_log.append(try audit.entry(arena, now, ms, tool, arguments, outcome));
}

fn beginResult(s: *json.Stringify, id: json.Value) !void {
    try s.beginObject();
    try s.objectField("jsonrpc");
    try s.write("2.0");
    try s.objectField("id");
    try s.write(id);
    try s.objectField("result");
}

fn endResult(s: *json.Stringify) !void {
    try s.endObject();
    try s.writer.writeByte('\n');
}

fn writeEmptyResult(out: *Writer, id: json.Value) !void {
    var s: json.Stringify = .{ .writer = out };
    try beginResult(&s, id);
    // Not `s.write(.{})`: an empty tuple is written as `[]`, and ping's
    // result must be an object.
    try s.beginObject();
    try s.endObject();
    try endResult(&s);
}

fn writeError(out: *Writer, id: json.Value, code: ErrorCode, message: []const u8) !void {
    var s: json.Stringify = .{ .writer = out };
    try s.write(.{
        .jsonrpc = "2.0",
        .id = id,
        .@"error" = .{ .code = @backingInt(code), .message = message },
    });
    try out.writeByte('\n');
}

// ---------------------------------------------------------------------------

fn expectResponse(conn: *tools.Connection, request: []const u8, expected_substrings: []const []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var ctx: Context = .{ .conn = conn };
    var out: Writer.Allocating = .init(arena);
    try handleMessage(&ctx, arena, request, &out.writer);
    const response = out.written();
    // Exactly one message per line.
    try std.testing.expectEqual(@as(usize, 1), std.mem.countScalar(u8, response, '\n'));
    try std.testing.expect(std.mem.endsWith(u8, response, "\n"));
    for (expected_substrings) |needle| {
        if (std.mem.find(u8, response, needle) == null) {
            std.debug.print("missing {s} in {s}\n", .{ needle, response });
            return error.TestUnexpectedResult;
        }
    }
}

fn unconfigured() tools.Connection {
    return .{ .io = std.testing.io, .gpa = std.testing.allocator, .configured_path = null };
}

test "initialize negotiates the protocol version" {
    var conn = unconfigured();
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}
    , &.{ "\"id\":1", "\"protocolVersion\":\"2025-03-26\"", "\"name\":\"tp-quicken-mcp\"" });
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2099-01-01"}}
    , &.{"\"protocolVersion\":\"2025-11-25\""});
}

test "initialize advertises the server name and version" {
    var conn = unconfigured();
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}
    , &.{"\"serverInfo\":{\"name\":\"" ++ server_name ++ "\",\"version\":\"" ++ server_version ++ "\"}"});
}

test "tools/list includes every tool, read-only" {
    var conn = unconfigured();
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":"a","method":"tools/list"}
    , &.{
        "\"id\":\"a\"",
        "\"name\":\"list_accounts\"",
        "\"name\":\"list_categories\"",
        "\"name\":\"query_transactions\"",
        "\"name\":\"spending_by_category\"",
        "\"name\":\"cash_flow\"",
        "\"name\":\"spending_over_time\"",
        "\"name\":\"search_payees\"",
        "\"name\":\"list_portfolio\"",
        "\"name\":\"list_renaming_rules\"",
        "\"name\":\"list_quickfill_rules\"",
        "\"name\":\"list_budgets\"",
        "\"name\":\"budget_vs_actual\"",
        "\"inputSchema\":{\"type\":\"object\"",
        "\"readOnlyHint\":true",
    });
}

test "a message with an id but no method is an invalid request; a response is ignored" {
    var conn = unconfigured();
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":9}
    , &.{ "\"id\":9", "-32600" });
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":"x","method":42}
    , &.{ "\"id\":\"x\"", "-32600" });

    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var ctx: Context = .{ .conn = &conn };
    for ([_][]const u8{
        \\{"jsonrpc":"2.0","id":9,"result":{}}
        ,
        \\{"jsonrpc":"2.0","id":9,"error":{"code":-1,"message":"no"}}
    }) |reply| {
        var out: Writer.Allocating = .init(arena_state.allocator());
        try handleMessage(&ctx, arena_state.allocator(), reply, &out.writer);
        try std.testing.expectEqualStrings("", out.written());
    }
}

test "unknown methods, unknown tools and bad JSON produce errors" {
    var conn = unconfigured();
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":2,"method":"resources/list"}
    , &.{"-32601"});
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"delete_everything"}}
    , &.{ "-32602", "Unknown tool: delete_everything" });
    try expectResponse(&conn, "{not json", &.{ "-32700", "\"id\":null" });
    try expectResponse(&conn, "[1,2]", &.{"-32600"});
}

test "ping answers with an empty object" {
    var conn = unconfigured();
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":8,"method":"ping"}
    , &.{"{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}"});
}

test "notifications get no response" {
    var conn = unconfigured();
    var ctx: Context = .{ .conn = &conn };
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var out: Writer.Allocating = .init(arena_state.allocator());
    try handleMessage(&ctx, arena_state.allocator(),
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
    , &out.writer);
    try std.testing.expectEqual(@as(usize, 0), out.written().len);
}

test "tool failures are results with isError" {
    var conn = unconfigured();
    try expectResponse(&conn,
        \\{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_accounts","arguments":{}}}
    , &.{ "\"isError\":true", "no Quicken file is configured" });
}

test "arguments that are not an object count as no arguments" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectResponse(&t.conn,
        \\{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"list_accounts","arguments":"oops"}}
    , &.{ "\"isError\":false", "Everyday Checking", "Rewards Card" });
    try expectResponse(&t.conn,
        \\{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"spending_by_category","arguments":[1]}}
    , &.{ "\"isError\":true", "'start_date' is required" });
}

test "a successful call returns the JSON rows as text" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try expectResponse(&t.conn,
        \\{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"list_accounts","arguments":{"account_type":"SAVINGS"}}}
    , &.{ "\"isError\":false", "\\\"name\\\":\\\"Old Savings\\\"" });
}

test "every tools/call is appended to the audit log, unknown tools too" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(std.testing.io, &dir_buf);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, "{s}/audit.log", .{dir_buf[0..dir_len]}, 0);

    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    var audit_log: audit.Log = .{ .path = path };
    var ctx: Context = .{ .conn = &t.conn, .audit = &audit_log };

    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: Writer.Allocating = .init(arena);
    try handleMessage(&ctx, arena,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_accounts","arguments":{"account_type":"checking"}}}
    , &out.writer);
    try handleMessage(&ctx, arena,
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"spending_by_category","arguments":{}}}
    , &out.writer);
    try handleMessage(&ctx, arena,
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"nope","arguments":{}}}
    , &out.writer);
    try handleMessage(&ctx, arena,
        \\{"jsonrpc":"2.0","id":4,"method":"ping"}
    , &out.writer);

    const got = try tmp.dir.readFileAlloc(std.testing.io, "audit.log", std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(got);
    var lines = std.mem.splitScalar(u8, got, '\n');
    const first = lines.next().?;
    try std.testing.expect(std.mem.find(u8, first, "\"tool\":\"list_accounts\",\"args\":{\"account_type\":\"checking\"},\"outcome\":\"ok\",\"result\":{\"bytes\":") != null);
    try std.testing.expect(std.mem.find(u8, first, "\"items\":1}") != null);
    // The result's content (here the balance) never reaches the log.
    try std.testing.expect(std.mem.find(u8, first, "1234.56") == null);
    const second = lines.next().?;
    try std.testing.expect(std.mem.find(u8, second, "\"outcome\":\"tool_error\",\"message\":\"Error: 'start_date' is required (YYYY-MM-DD)\"") != null);
    const third = lines.next().?;
    try std.testing.expect(std.mem.find(u8, third, "\"outcome\":\"invalid_params\",\"message\":\"Unknown tool: nope\"") != null);
    try std.testing.expectEqualStrings("", lines.next().?); // ping is not a tool call
    try std.testing.expect(lines.next() == null);
}

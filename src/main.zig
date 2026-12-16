//! tp-quicken-mcp: speaks MCP over stdio; logs go to stderr. The line loop
//! is ported from tp-things3-mcp's src/main.zig.

const std = @import("std");
const lib = @import("tp_quicken_mcp");
const mcp = lib.mcp;
const audit = lib.audit;

pub const std_options: std.Options = .{
    .log_level = .info,
};

const usage =
    \\usage: tp_quicken_mcp [--db <path>]
    \\       tp_quicken_mcp --version
    \\
    \\Serves MCP over stdio. The Quicken file is --db, or else QUICKEN_DB_PATH:
    \\a .quicken bundle or the data file inside it.
    \\
;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (wantsVersion(args)) {
        // Nothing is served in this mode, so stdout is free for plain text.
        var buf: [64]u8 = undefined;
        var out = std.Io.File.stdout().writer(io, &buf);
        try out.interface.print("{s} {s}\n", .{ mcp.server_name, mcp.server_version });
        return out.interface.flush();
    }
    const db_path = dbPath(args, init.environ_map) catch {
        std.debug.print("{s}", .{usage});
        std.process.exit(2);
    };

    var conn: lib.tools.Connection = .{ .io = io, .gpa = gpa, .configured_path = db_path };
    defer conn.deinit();
    var ctx: mcp.Context = .{ .conn = &conn };

    var diag_buf: [256]u8 = undefined;
    var diag: std.Io.Writer = .fixed(&diag_buf);
    const audit_path = audit.path(init.arena.allocator(), init.environ_map, &diag) catch |err| switch (err) {
        error.InvalidConfig => {
            std.log.err("{s}", .{diag.buffered()});
            std.process.exit(1);
        },
        error.OutOfMemory => return err,
    };
    var audit_log: audit.Log = undefined;
    if (audit_path) |path| {
        audit_log = .{ .path = path };
        // A missing directory only means unlogged calls; Log.append warns once.
        audit.makePath(gpa, std.fs.path.dirname(path) orelse "/") catch {};
        ctx.audit = &audit_log;
    }

    var in_buf: [64 * 1024]u8 = undefined;
    var stdin = std.Io.File.stdin().reader(io, &in_buf);
    var out_buf: [64 * 1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buf);

    // Messages can exceed the read buffer, so lines are gathered into a
    // growable buffer.
    var line: std.Io.Writer.Allocating = .init(gpa);
    defer line.deinit();

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();

    std.log.info("{s} {s} ready on stdio (SQLite {s}); Quicken file: {s}; audit: {s}", .{
        mcp.server_name,
        mcp.server_version,
        lib.sqlite.version(),
        if (db_path == null) "not configured, set QUICKEN_DB_PATH" else "configured",
        audit_path orelse "off",
    });

    while (true) {
        line.clearRetainingCapacity();
        _ = stdin.interface.streamDelimiter(&line.writer, '\n') catch |err| switch (err) {
            error.EndOfStream => if (line.written().len == 0) break,
            else => return err,
        };
        // Skip the delimiter; at end of stream there is none.
        stdin.interface.toss(@min(stdin.interface.bufferedLen(), 1));

        const message = std.mem.trim(u8, line.written(), " \t\r\n");
        if (message.len == 0) continue;

        _ = arena_state.reset(.retain_capacity);
        respond(&ctx, arena_state.allocator(), message, &stdout.interface) catch |err| switch (err) {
            // The client closed its end of the pipe; nobody is listening.
            error.WriteFailed => break,
            else => return err,
        };
    }
}

fn respond(ctx: *mcp.Context, arena: std.mem.Allocator, message: []const u8, out: *std.Io.Writer) !void {
    try mcp.handleMessage(ctx, arena, message, out);
    try out.flush();
}

/// Only as the sole argument, so `--db --version` still names a file.
fn wantsVersion(args: []const [:0]const u8) bool {
    return args.len == 2 and std.mem.eql(u8, args[1], "--version");
}

test "--version counts only as the sole argument" {
    try std.testing.expect(wantsVersion(&.{ "x", "--version" }));
    try std.testing.expect(!wantsVersion(&.{"x"}));
    try std.testing.expect(!wantsVersion(&.{ "x", "--db", "--version" }));
}

/// `--db <path>` wins over QUICKEN_DB_PATH; null when neither is set.
fn dbPath(args: []const [:0]const u8, environ: *const std.process.Environ.Map) error{Usage}!?[]const u8 {
    var path: ?[]const u8 = environ.get("QUICKEN_DB_PATH");
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--db") and i + 1 < args.len) {
            i += 1;
            path = args[i];
        } else return error.Usage;
    }
    if (path) |p| if (p.len == 0) return null;
    return path;
}

test "--db wins over QUICKEN_DB_PATH, and empty means unset" {
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    try std.testing.expectEqual(@as(?[]const u8, null), try dbPath(&.{"x"}, &environ));
    try environ.put("QUICKEN_DB_PATH", "/env/A.quicken");
    try std.testing.expectEqualStrings("/env/A.quicken", (try dbPath(&.{"x"}, &environ)).?);
    try std.testing.expectEqualStrings("/arg/B.quicken", (try dbPath(&.{ "x", "--db", "/arg/B.quicken" }, &environ)).?);
    try std.testing.expectError(error.Usage, dbPath(&.{ "x", "--db" }, &environ));
    try std.testing.expectError(error.Usage, dbPath(&.{ "x", "--verbose" }, &environ));
    try environ.put("QUICKEN_DB_PATH", "");
    try std.testing.expectEqual(@as(?[]const u8, null), try dbPath(&.{"x"}, &environ));
}

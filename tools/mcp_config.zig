//! Build-time helper that adds the server entry from config/mcp.json to an
//! MCP client's configuration file, or removes it again. Run by the
//! install-*/uninstall-* steps in build.zig.
//!
//!   mcp_config name <template>
//!   mcp_config entry <template> <binary>                prints the entry as JSON
//!   mcp_config install-json <template> <binary> <file>   mcpServers JSON (Claude Desktop)
//!   mcp_config uninstall-json <template> <file>
//!   mcp_config install-toml <template> <binary> <file>   [mcp_servers.*] TOML (ChatGPT, Codex)
//!   mcp_config uninstall-toml <template> <file>
//!
//! Other servers and settings in the file are kept. Before changing an
//! existing file, its previous contents are saved next to it as `<file>.bak`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = Io.Dir;
const json = std.json;

/// Replaced by the installed binary's absolute path.
const placeholder = "@TP_QUICKEN_MCP@";
const max_file = 16 * 1024 * 1024;

const Entry = struct {
    name: []const u8,
    /// The server object, e.g. {"command": "...", "env": {...}}.
    value: json.Value,
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    var stderr_buf: [1024]u8 = undefined;
    var stderr = Io.File.stderr().writer(io, &stderr_buf);
    const err_out = &stderr.interface;

    run(arena, io, argv) catch |err| {
        switch (err) {
            error.Usage => try err_out.writeAll(usage),
            else => try err_out.print("mcp_config: {t}\n", .{err}),
        }
        try err_out.flush();
        return 1;
    };
    return 0;
}

const usage =
    \\usage: mcp_config name <template>
    \\       mcp_config entry <template> <binary>
    \\       mcp_config (install-json|install-toml) <template> <binary> <file>
    \\       mcp_config (uninstall-json|uninstall-toml) <template> <file>
    \\
;

fn run(arena: Allocator, io: Io, argv: []const [:0]const u8) !void {
    if (argv.len < 3) return error.Usage;
    const cmd = argv[1];
    const template = argv[2];
    const args = argv[3..];

    var stdout_buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &stdout_buf);
    const out = &stdout.interface;

    if (eql(cmd, "name") and args.len == 0) {
        const entry = try loadEntry(arena, io, template, null);
        try out.print("{s}\n", .{entry.name});
    } else if (eql(cmd, "entry") and args.len == 1) {
        const entry = try loadEntry(arena, io, template, args[0]);
        try json.Stringify.value(entry.value, .{}, out);
        try out.writeByte('\n');
    } else if (eql(cmd, "install-json") and args.len == 2) {
        const entry = try loadEntry(arena, io, template, args[0]);
        const old = try readOptional(arena, io, args[1]);
        try update(arena, io, args[1], old, try jsonInstall(arena, old, entry), out);
    } else if (eql(cmd, "uninstall-json") and args.len == 1) {
        const entry = try loadEntry(arena, io, template, null);
        const old = try readOptional(arena, io, args[0]) orelse return notFound(out, args[0]);
        try update(arena, io, args[0], old, try jsonUninstall(arena, old, entry.name), out);
    } else if (eql(cmd, "install-toml") and args.len == 2) {
        const entry = try loadEntry(arena, io, template, args[0]);
        const old = try readOptional(arena, io, args[1]);
        try update(arena, io, args[1], old, try tomlInstall(arena, old orelse "", entry), out);
    } else if (eql(cmd, "uninstall-toml") and args.len == 1) {
        const entry = try loadEntry(arena, io, template, null);
        const old = try readOptional(arena, io, args[0]) orelse return notFound(out, args[0]);
        try update(arena, io, args[0], old, try tomlRemove(arena, old, entry.name), out);
    } else return error.Usage;
    try out.flush();
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn notFound(out: *Io.Writer, path: []const u8) !void {
    try out.print("{s} does not exist; nothing to remove\n", .{path});
    try out.flush();
}

/// The single server in the template's `mcpServers`, with the placeholder
/// replaced by `binary` when given.
fn loadEntry(arena: Allocator, io: Io, template: []const u8, binary: ?[]const u8) !Entry {
    var text = try Dir.cwd().readFileAlloc(io, template, arena, .limited(max_file));
    if (binary) |b| {
        if (!std.fs.path.isAbsolute(b)) return error.BinaryPathNotAbsolute;
        // JSON-escape the path before splicing it into the template text.
        const quoted = try json.Stringify.valueAlloc(arena, b, .{});
        text = try std.mem.replaceOwned(u8, arena, text, placeholder, quoted[1 .. quoted.len - 1]);
    }
    const root = try json.parseFromSliceLeaky(json.Value, arena, text, .{});
    const servers = field(root, "mcpServers") orelse return error.TemplateWithoutMcpServers;
    if (servers != .object or servers.object.count() != 1) return error.TemplateNeedsExactlyOneServer;
    const name = servers.object.keys()[0];
    const value = servers.object.values()[0];
    if (value != .object or field(value, "command") == null) return error.TemplateServerWithoutCommand;
    return .{ .name = name, .value = value };
}

fn field(v: json.Value, name: []const u8) ?json.Value {
    return if (v == .object) v.object.get(name) else null;
}

fn readOptional(arena: Allocator, io: Io, path: []const u8) !?[]const u8 {
    return Dir.cwd().readFileAlloc(io, path, arena, .limited(max_file)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
}

/// Writes `new` to `path` if it differs from `old`: the old contents go to
/// `<path>.bak`, the new ones to a temporary file renamed over `path`, which
/// keeps its permissions.
fn update(arena: Allocator, io: Io, path: []const u8, old: ?[]const u8, new: []const u8, out: *Io.Writer) !void {
    const cwd = Dir.cwd();
    if (old) |o| if (eql(o, new)) {
        try out.print("{s} is already up to date\n", .{path});
        return;
    };
    var permissions: Io.File.Permissions = .default_file;
    if (old) |o| {
        permissions = (try cwd.statFile(io, path, .{})).permissions;
        const backup = try arena.print("{s}.bak", .{path});
        try cwd.writeFile(io, .{ .sub_path = backup, .data = o, .flags = .{ .permissions = permissions } });
        try out.print("saved the previous {s} as {s}\n", .{ path, backup });
    } else if (std.fs.path.dirname(path)) |dir| {
        try cwd.createDirPath(io, dir);
    }
    const tmp = try arena.print("{s}.tmp", .{path});
    try cwd.writeFile(io, .{ .sub_path = tmp, .data = new, .flags = .{ .permissions = permissions } });
    try Dir.rename(cwd, tmp, cwd, path, io);
    try out.print("updated {s}\n", .{path});
}

// --- JSON (mcpServers) -----------------------------------------------------

fn jsonInstall(arena: Allocator, old: ?[]const u8, entry: Entry) ![]const u8 {
    var root: json.Value = if (old) |o| try parseConfig(arena, o) else .{ .object = .empty };
    const servers = try root.object.getOrPut(arena, "mcpServers");
    if (!servers.found_existing or servers.value_ptr.* != .object) servers.value_ptr.* = .{ .object = .empty };
    try servers.value_ptr.object.put(arena, entry.name, entry.value);
    return stringifyConfig(arena, root);
}

fn jsonUninstall(arena: Allocator, old: []const u8, name: []const u8) ![]const u8 {
    var root = try parseConfig(arena, old);
    const servers = root.object.getPtr("mcpServers") orelse return old;
    // Leave the file untouched (not even reformatted) when there's nothing to remove.
    if (servers.* != .object or !servers.object.orderedRemove(name)) return old;
    return stringifyConfig(arena, root);
}

fn parseConfig(arena: Allocator, text: []const u8) !json.Value {
    if (std.mem.trim(u8, text, " \t\r\n").len == 0) return .{ .object = .empty };
    const root = try json.parseFromSliceLeaky(json.Value, arena, text, .{});
    if (root != .object) return error.ConfigIsNotAJsonObject;
    return root;
}

fn stringifyConfig(arena: Allocator, root: json.Value) ![]const u8 {
    const text = try json.Stringify.valueAlloc(arena, root, .{ .whitespace = .indent_2 });
    return arena.print("{s}\n", .{text});
}

// --- TOML ([mcp_servers.<name>]) -------------------------------------------

fn tomlInstall(arena: Allocator, old: []const u8, entry: Entry) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const kept = std.mem.trimEnd(u8, try tomlRemove(arena, old, entry.name), " \t\r\n");
    if (kept.len > 0) try out.print(arena, "{s}\n\n", .{kept});

    try out.print(arena, "[mcp_servers.{s}]\n", .{entry.name});
    var subtables: std.ArrayList([]const u8) = .empty;
    var it = entry.value.object.iterator();
    while (it.next()) |kv| {
        if (kv.value_ptr.* == .object) {
            try subtables.append(arena, kv.key_ptr.*);
            continue;
        }
        try out.print(arena, "{s} = ", .{kv.key_ptr.*});
        try tomlValue(arena, &out, kv.value_ptr.*);
        try out.append(arena, '\n');
    }
    for (subtables.items) |key| {
        try out.print(arena, "\n[mcp_servers.{s}.{s}]\n", .{ entry.name, key });
        var sub = entry.value.object.get(key).?.object.iterator();
        while (sub.next()) |kv| {
            try out.print(arena, "{s} = ", .{kv.key_ptr.*});
            try tomlValue(arena, &out, kv.value_ptr.*);
            try out.append(arena, '\n');
        }
    }
    return out.items;
}

/// Strings, booleans, numbers and arrays of them. JSON string escapes are
/// valid TOML basic-string escapes, so strings are written as JSON.
fn tomlValue(arena: Allocator, out: *std.ArrayList(u8), v: json.Value) !void {
    switch (v) {
        .string, .bool, .integer, .float => try out.appendSlice(arena, try json.Stringify.valueAlloc(arena, v, .{})),
        .array => |a| {
            try out.append(arena, '[');
            for (a.items, 0..) |item, i| {
                if (i > 0) try out.appendSlice(arena, ", ");
                try tomlValue(arena, out, item);
            }
            try out.append(arena, ']');
        },
        else => return error.UnsupportedTemplateValue,
    }
}

/// `text` without the `[mcp_servers.<name>]` table and its subtables.
fn tomlRemove(arena: Allocator, text: []const u8, name: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var skipping = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (lines.index == null and line.len == 0) break; // after the final '\n'
        const t = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, t, "[")) skipping = try isServerHeader(arena, t, name);
        if (skipping) continue;
        try out.appendSlice(arena, line);
        try out.append(arena, '\n');
    }
    if (!std.mem.endsWith(u8, text, "\n") and out.items.len > 0) out.items.len -= 1;
    return out.items;
}

/// True for `[mcp_servers.<name>]`, `[mcp_servers."<name>"]` and their
/// subtables such as `[mcp_servers.<name>.env]`.
fn isServerHeader(arena: Allocator, header: []const u8, name: []const u8) !bool {
    var buf: std.ArrayList(u8) = .empty;
    for (header) |c| if (c != ' ' and c != '\t') try buf.append(arena, c);
    const h = buf.items;
    for ([_][]const u8{ try arena.print("[mcp_servers.{s}", .{name}), try arena.print("[mcp_servers.\"{s}\"", .{name}) }) |prefix| {
        if (!std.mem.startsWith(u8, h, prefix)) continue;
        const rest = h[prefix.len..];
        if (rest.len > 0 and (rest[0] == ']' or rest[0] == '.')) return true;
    }
    return false;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

test {
    _ = &main; // so `zig build test` also type-checks the command-line code
}

fn testEntry(arena: Allocator) !Entry {
    const v = try json.parseFromSliceLeaky(json.Value, arena,
        \\{"command":"/Users/me/.local/bin/things3-mcp","env":{"THINGS3_MCP_AUDIT":"1"}}
    , .{});
    return .{ .name = "things", .value = v };
}

test "json: adds the server and keeps the others" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const got = try jsonInstall(a,
        \\{"mcpServers":{"Wolfram":{"command":"/w"}},"other":true}
    , try testEntry(a));
    try testing.expectEqualStrings(
        \\{
        \\  "mcpServers": {
        \\    "Wolfram": {
        \\      "command": "/w"
        \\    },
        \\    "things": {
        \\      "command": "/Users/me/.local/bin/things3-mcp",
        \\      "env": {
        \\        "THINGS3_MCP_AUDIT": "1"
        \\      }
        \\    }
        \\  },
        \\  "other": true
        \\}
        \\
    , got);
    const removed = try jsonUninstall(a, got, "things");
    try testing.expect(std.mem.find(u8, removed, "things") == null);
    try testing.expect(std.mem.find(u8, removed, "Wolfram") != null);
}

test "json: a missing or empty file gets a fresh config" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const fresh = try jsonInstall(a, null, try testEntry(a));
    try testing.expect(std.mem.startsWith(u8, fresh, "{\n  \"mcpServers\": {\n    \"things\": {"));
    try testing.expectEqualStrings(fresh, try jsonInstall(a, "\n", try testEntry(a)));
}

test "toml: replaces the server's tables and keeps the rest" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const old =
        \\model = "gpt-5"
        \\
        \\[mcp_servers.things]
        \\command = "/old/path"
        \\
        \\[mcp_servers.things.env]
        \\THINGSDB = "/x"
        \\
        \\[mcp_servers.thingsish]
        \\command = "/keep"
        \\
    ;
    try testing.expectEqualStrings(
        \\model = "gpt-5"
        \\
        \\[mcp_servers.thingsish]
        \\command = "/keep"
        \\
        \\[mcp_servers.things]
        \\command = "/Users/me/.local/bin/things3-mcp"
        \\
        \\[mcp_servers.things.env]
        \\THINGS3_MCP_AUDIT = "1"
        \\
    , try tomlInstall(a, old, try testEntry(a)));
    const removed = try tomlRemove(a, old, "things");
    try testing.expect(std.mem.find(u8, removed, "/old/path") == null);
    try testing.expect(std.mem.find(u8, removed, "[mcp_servers.thingsish]") != null);
}

test "toml: quoted table names and escapes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expectEqualStrings("a = 1\n", try tomlRemove(a, "a = 1\n[ mcp_servers.\"things\" ]\ncommand = \"/x\"\n", "things"));
    var out: std.ArrayList(u8) = .empty;
    try tomlValue(a, &out, .{ .string = "C:\\a \"b\"" });
    try testing.expectEqualStrings("\"C:\\\\a \\\"b\\\"\"", out.items);
}

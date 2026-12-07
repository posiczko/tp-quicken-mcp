//! The lazily opened, read-only connection to the user's Quicken database.
//! Opened on the first tool call, so the server starts without a valid
//! path; checked on every call because Quicken swaps `<bundle>/data` for an
//! encrypted stub when it closes the file, and back when it opens it.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");

pub const Error = error{
    /// Neither QUICKEN_DB_PATH nor --db was given.
    NoDatabaseConfigured,
    /// The configured bundle or file does not exist.
    DatabaseNotFound,
    /// SQLite could not open the file at all.
    DatabaseUnreadable,
    /// The file is the locked stub (or encrypted): Quicken is not running
    /// with this file open.
    QuickenNotRunning,
    /// Quicken holds a write lock right now; the next call may succeed.
    DatabaseBusy,
};

pub const Connection = struct {
    io: Io,
    gpa: Allocator,
    /// The user's setting: a `.quicken` bundle or its `data` file.
    configured_path: ?[]const u8,
    data_path: ?[:0]u8 = null,
    db: ?sqlite.Db = null,
    /// What the file looked like when `db` was opened.
    opened: Identity = undefined,
    /// How long a query waits while Quicken is writing. Tests set 0.
    busy_timeout_ms: c_int = 2000,

    pub fn deinit(c: *Connection) void {
        c.close();
        if (c.data_path) |p| c.gpa.free(p);
        c.data_path = null;
    }

    /// Returns an open database holding real Quicken data, reopening it when
    /// the file on disk was replaced since the last call.
    pub fn get(c: *Connection) (Error || Allocator.Error || Io.Dir.StatFileError)!sqlite.Db {
        const configured = c.configured_path orelse return error.NoDatabaseConfigured;
        if (c.data_path == null) c.data_path = try resolveDataPath(c.gpa, c.io, configured);
        const path = c.data_path.?;

        const stat = Io.Dir.cwd().statFile(c.io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => {
                c.close();
                return error.DatabaseNotFound;
            },
            else => |e| return e,
        };
        const now: Identity = .of(stat);
        if (c.db != null and !std.meta.eql(now, c.opened)) c.close();
        if (c.db) |db| return db;

        const db = sqlite.Db.open(path, .read_only) catch return error.DatabaseUnreadable;
        errdefer db.close();
        db.setBusyTimeout(c.busy_timeout_ms);
        if (!try hasQuickenData(db)) return error.QuickenNotRunning;
        c.db = db;
        c.opened = now;
        return db;
    }

    fn close(c: *Connection) void {
        if (c.db) |db| db.close();
        c.db = null;
    }
};

/// Tells one state of the data file from the next. Quicken usually swaps the
/// file (a new inode), but a file rewritten in place keeps its inode, and a
/// connection opened before the rewrite would go on reading stale or
/// unreadable pages. Every save changes the modification time, so the file is
/// also reopened after each save; opening took about a millisecond on a 49 MB file.
const Identity = struct {
    inode: Io.File.INode,
    size: u64,
    mtime_ns: i96,

    fn of(stat: Io.File.Stat) Identity {
        return .{ .inode = stat.inode, .size = stat.size, .mtime_ns = stat.mtime.nanoseconds };
    }
};

/// A bundle directory means its `data` file; anything else is taken as the
/// data file itself.
pub fn resolveDataPath(gpa: Allocator, io: Io, configured: []const u8) (Error || Allocator.Error || Io.Dir.StatFileError)![:0]u8 {
    const stat = Io.Dir.cwd().statFile(io, configured, .{}) catch |err| switch (err) {
        error.FileNotFound => return error.DatabaseNotFound,
        else => |e| return e,
    };
    if (stat.kind == .directory) return std.fs.path.joinZ(gpa, &.{ configured, "data" });
    return gpa.dupeSentinel(u8, configured, 0);
}

/// The stub Quicken leaves behind has Core Data metadata but no ZACCOUNT;
/// an encrypted file fails to query at all.
fn hasQuickenData(db: sqlite.Db) error{DatabaseBusy}!bool {
    const n = db.queryInt("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'ZACCOUNT'", &.{}) catch |err| switch (err) {
        // Quicken's database uses a rollback journal, so a save in progress
        // blocks readers. That is not the locked stub.
        error.SqliteBusy => return error.DatabaseBusy,
        else => return false,
    };
    return (n orelse 0) > 0;
}

// ---------------------------------------------------------------------------

const fixture = @import("fixture.zig");

fn connect(path: ?[]const u8) Connection {
    return .{ .io = std.testing.io, .gpa = std.testing.allocator, .configured_path = path };
}

test "accepts the bundle or its data file" {
    var bundle = try fixture.TempBundle.create(std.testing.allocator, .unlocked);
    defer bundle.deinit(std.testing.allocator);

    for ([_][]const u8{ bundle.bundle_path, bundle.data_path }) |path| {
        var c = connect(path);
        defer c.deinit();
        const db = try c.get();
        try std.testing.expectEqual(@as(?i64, 4), try db.queryInt("SELECT count(*) FROM ZACCOUNT", &.{}));
        try std.testing.expectEqualStrings(bundle.data_path, c.data_path.?);
    }
}

test "a bundle path with a trailing slash still finds its data file" {
    var bundle = try fixture.TempBundle.create(std.testing.allocator, .unlocked);
    defer bundle.deinit(std.testing.allocator);
    const with_slash = try std.mem.concat(std.testing.allocator, u8, &.{ bundle.bundle_path, "/" });
    defer std.testing.allocator.free(with_slash);

    var c = connect(with_slash);
    defer c.deinit();
    _ = try c.get();
}

test "reports a missing configuration, a missing file and a locked file" {
    var none = connect(null);
    defer none.deinit();
    try std.testing.expectError(error.NoDatabaseConfigured, none.get());

    var missing = connect("/nonexistent/Nothing.quicken");
    defer missing.deinit();
    try std.testing.expectError(error.DatabaseNotFound, missing.get());

    var stub = try fixture.TempBundle.create(std.testing.allocator, .locked_stub);
    defer stub.deinit(std.testing.allocator);
    var locked = connect(stub.bundle_path);
    defer locked.deinit();
    try std.testing.expectError(error.QuickenNotRunning, locked.get());
}

test "an encrypted data file counts as locked" {
    // The failure is expected; keep its warning out of the test output.
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    var bundle = try fixture.TempBundle.create(std.testing.allocator, .unlocked);
    defer bundle.deinit(std.testing.allocator);
    try bundle.tmp.dir.deleteFile(std.testing.io, fixture.bundle_name ++ "/data");
    try bundle.tmp.dir.writeFile(std.testing.io, .{ .sub_path = fixture.bundle_name ++ "/data", .data = "\x0a\x00\x00\x00\x00\x00\x00\x00\x07Quicken: stands in for encrypted bytes, which are not an SQLite database." });

    var c = connect(bundle.bundle_path);
    defer c.deinit();
    try std.testing.expectError(error.QuickenNotRunning, c.get());
}

test "a database busy with a write is reported as busy, not as locked" {
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    var bundle = try fixture.TempBundle.create(std.testing.allocator, .unlocked);
    defer bundle.deinit(std.testing.allocator);
    const writer = try sqlite.Db.open(bundle.data_path, .read_write_create);
    defer writer.close();
    try writer.exec("BEGIN EXCLUSIVE");

    var c = connect(bundle.bundle_path);
    defer c.deinit();
    c.busy_timeout_ms = 0;
    try std.testing.expectError(error.DatabaseBusy, c.get());
    try writer.exec("COMMIT");
    _ = try c.get();
}

test "a data file rewritten in place is opened afresh" {
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    var bundle = try fixture.TempBundle.create(std.testing.allocator, .unlocked);
    defer bundle.deinit(std.testing.allocator);
    var c = connect(bundle.bundle_path);
    defer c.deinit();
    _ = try c.get();
    const before = try Io.Dir.cwd().statFile(std.testing.io, bundle.data_path, .{});

    // Overwritten without being deleted first, so the inode stays the same.
    try bundle.tmp.dir.writeFile(std.testing.io, .{ .sub_path = fixture.bundle_name ++ "/data", .data = "\x0a\x00\x00\x00\x00\x00\x00\x00\x07Quicken: stands in for encrypted bytes." });
    const after = try Io.Dir.cwd().statFile(std.testing.io, bundle.data_path, .{});
    try std.testing.expectEqual(before.inode, after.inode);
    try std.testing.expectError(error.QuickenNotRunning, c.get());
}

test "follows Quicken closing and reopening the file" {
    var bundle = try fixture.TempBundle.create(std.testing.allocator, .unlocked);
    defer bundle.deinit(std.testing.allocator);
    var c = connect(bundle.bundle_path);
    defer c.deinit();

    _ = try c.get();
    try bundle.replace(.locked_stub); // Quicken quits
    try std.testing.expectError(error.QuickenNotRunning, c.get());
    try bundle.replace(.unlocked); // Quicken opens the file again
    const db = try c.get();
    try std.testing.expectEqual(@as(?i64, 4), try db.queryInt("SELECT count(*) FROM ZACCOUNT", &.{}));

    try bundle.tmp.dir.deleteFile(std.testing.io, fixture.bundle_name ++ "/data");
    try std.testing.expectError(error.DatabaseNotFound, c.get());
}

//! Minimal hand-written bindings to libsqlite3, plus a thin wrapper.
//! Adapted from tp-things3-mcp's src/sqlite.zig, with float/null binding and
//! a read-write mode (used only to build test fixtures) added. SQLite is
//! linked statically from Homebrew (ADR 0001); no headers or translate-c.

const std = @import("std");

// Failures are reported to the client as tool errors, so they are logged as
// warnings: an error-level log would also fail any test that exercises them.
const log = std.log.scoped(.sqlite);

const Handle = opaque {};
const StmtHandle = opaque {};

const SQLITE_OK = 0;
const SQLITE_ROW = 100;
const SQLITE_DONE = 101;
const SQLITE_BUSY = 5;
const SQLITE_NULL = 5;
const SQLITE_OPEN_READONLY = 0x00000001;
const SQLITE_OPEN_READWRITE = 0x00000002;
const SQLITE_OPEN_CREATE = 0x00000004;

extern "c" fn sqlite3_libversion() [*:0]const u8;
extern "c" fn sqlite3_open_v2(filename: [*:0]const u8, db: *?*Handle, flags: c_int, vfs: ?[*:0]const u8) c_int;
extern "c" fn sqlite3_close_v2(db: ?*Handle) c_int;
extern "c" fn sqlite3_errmsg(db: ?*Handle) [*:0]const u8;
extern "c" fn sqlite3_busy_timeout(db: *Handle, ms: c_int) c_int;
extern "c" fn sqlite3_exec(db: *Handle, sql: [*:0]const u8, callback: ?*const anyopaque, arg: ?*anyopaque, errmsg: ?*?[*:0]u8) c_int;
extern "c" fn sqlite3_prepare_v2(db: *Handle, sql: [*]const u8, n_byte: c_int, stmt: *?*StmtHandle, tail: ?*[*]const u8) c_int;
extern "c" fn sqlite3_finalize(stmt: ?*StmtHandle) c_int;
extern "c" fn sqlite3_step(stmt: *StmtHandle) c_int;
// The destructor is always SQLITE_STATIC (null): bound slices must outlive the
// statement, which holds because every statement is finalized before its
// arena is freed.
extern "c" fn sqlite3_bind_text(stmt: *StmtHandle, index: c_int, text: [*]const u8, n: c_int, destructor: ?*const anyopaque) c_int;
extern "c" fn sqlite3_bind_int64(stmt: *StmtHandle, index: c_int, value: i64) c_int;
extern "c" fn sqlite3_bind_double(stmt: *StmtHandle, index: c_int, value: f64) c_int;
extern "c" fn sqlite3_bind_null(stmt: *StmtHandle, index: c_int) c_int;
extern "c" fn sqlite3_column_type(stmt: *StmtHandle, col: c_int) c_int;
extern "c" fn sqlite3_column_int64(stmt: *StmtHandle, col: c_int) i64;
extern "c" fn sqlite3_column_text(stmt: *StmtHandle, col: c_int) ?[*]const u8;
extern "c" fn sqlite3_column_bytes(stmt: *StmtHandle, col: c_int) c_int;

pub const Error = error{
    SqliteOpen,
    SqlitePrepare,
    SqliteBind,
    SqliteStep,
    SqliteExec,
    /// Another connection holds a lock, for longer than the busy timeout.
    SqliteBusy,
};

/// Extended result codes keep the primary code in their low byte.
fn isBusy(rc: c_int) bool {
    return rc & 0xff == SQLITE_BUSY;
}

/// The linked SQLite version, e.g. "3.54.1".
pub fn version() []const u8 {
    return std.mem.span(sqlite3_libversion());
}

pub const Mode = enum { read_only, read_write_create };

pub const Db = struct {
    handle: *Handle,

    /// Opens `path`. The Quicken database is only ever opened `.read_only`;
    /// `.read_write_create` exists for building test fixtures. Errors are
    /// logged without the path, which may name the user's Quicken file.
    pub fn open(path: [:0]const u8, mode: Mode) Error!Db {
        const flags: c_int = switch (mode) {
            .read_only => SQLITE_OPEN_READONLY,
            .read_write_create => SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
        };
        var handle: ?*Handle = null;
        if (sqlite3_open_v2(path.ptr, &handle, flags, null) != SQLITE_OK) {
            log.warn("sqlite open failed: {s}", .{sqlite3_errmsg(handle)});
            _ = sqlite3_close_v2(handle);
            return error.SqliteOpen;
        }
        // Quicken writes while we read; a short busy timeout rides out its locks.
        _ = sqlite3_busy_timeout(handle.?, 2000);
        return .{ .handle = handle.? };
    }

    /// How long a statement waits for another connection's lock.
    pub fn setBusyTimeout(db: Db, ms: c_int) void {
        _ = sqlite3_busy_timeout(db.handle, ms);
    }

    pub fn close(db: Db) void {
        _ = sqlite3_close_v2(db.handle);
    }

    /// Runs one or more statements that return no rows.
    pub fn exec(db: Db, sql: [:0]const u8) Error!void {
        if (sqlite3_exec(db.handle, sql.ptr, null, null, null) != SQLITE_OK) {
            log.warn("sqlite exec failed: {s}", .{sqlite3_errmsg(db.handle)});
            return error.SqliteExec;
        }
    }

    pub fn prepare(db: Db, sql: []const u8) Error!Stmt {
        var stmt: ?*StmtHandle = null;
        const rc = sqlite3_prepare_v2(db.handle, sql.ptr, @intCast(sql.len), &stmt, null);
        if (rc != SQLITE_OK) {
            log.warn("sqlite prepare failed: {s}", .{sqlite3_errmsg(db.handle)});
            return if (isBusy(rc)) error.SqliteBusy else error.SqlitePrepare;
        }
        return .{ .handle = stmt.?, .db = db.handle };
    }

    /// First column of the first row as text, copied into `gpa`; null when
    /// there is no row or the value is NULL.
    pub fn queryText(db: Db, gpa: std.mem.Allocator, sql: []const u8, params: []const Param) (Error || error{OutOfMemory})!?[]const u8 {
        const stmt = try db.prepare(sql);
        defer stmt.deinit();
        try stmt.bindAll(params);
        if (!try stmt.step()) return null;
        return stmt.text(gpa, 0);
    }

    /// First column of the first row as an integer; null when there is no
    /// row or the value is NULL.
    pub fn queryInt(db: Db, sql: []const u8, params: []const Param) Error!?i64 {
        const stmt = try db.prepare(sql);
        defer stmt.deinit();
        try stmt.bindAll(params);
        if (!try stmt.step()) return null;
        return stmt.int(0);
    }
};

pub const Param = union(enum) {
    null,
    int: i64,
    float: f64,
    text: []const u8,
};

pub const Stmt = struct {
    handle: *StmtHandle,
    db: *Handle,

    pub fn deinit(stmt: Stmt) void {
        _ = sqlite3_finalize(stmt.handle);
    }

    /// Binds `params` to ?1, ?2, … in order.
    pub fn bindAll(stmt: Stmt, params: []const Param) Error!void {
        for (params, 1..) |param, i| {
            const index: c_int = @intCast(i);
            const rc = switch (param) {
                .null => sqlite3_bind_null(stmt.handle, index),
                .int => |v| sqlite3_bind_int64(stmt.handle, index, v),
                .float => |v| sqlite3_bind_double(stmt.handle, index, v),
                .text => |t| sqlite3_bind_text(stmt.handle, index, t.ptr, @intCast(t.len), null),
            };
            if (rc != SQLITE_OK) return error.SqliteBind;
        }
    }

    /// Returns true when a row is available, false when done.
    pub fn step(stmt: Stmt) Error!bool {
        return switch (sqlite3_step(stmt.handle)) {
            SQLITE_ROW => true,
            SQLITE_DONE => false,
            else => |rc| {
                log.warn("sqlite step failed: {s}", .{sqlite3_errmsg(stmt.db)});
                return if (isBusy(rc)) error.SqliteBusy else error.SqliteStep;
            },
        };
    }

    pub fn isNull(stmt: Stmt, col: usize) bool {
        return sqlite3_column_type(stmt.handle, @intCast(col)) == SQLITE_NULL;
    }

    pub fn int(stmt: Stmt, col: usize) ?i64 {
        if (stmt.isNull(col)) return null;
        return sqlite3_column_int64(stmt.handle, @intCast(col));
    }

    /// Copies the column into `gpa`; the sqlite buffer is only valid until
    /// the next step.
    pub fn text(stmt: Stmt, gpa: std.mem.Allocator, col: usize) error{OutOfMemory}!?[]const u8 {
        if (stmt.isNull(col)) return null;
        const ptr = sqlite3_column_text(stmt.handle, @intCast(col)) orelse return null;
        const len: usize = @intCast(sqlite3_column_bytes(stmt.handle, @intCast(col)));
        return try gpa.dupe(u8, ptr[0..len]);
    }
};

// ---------------------------------------------------------------------------

/// Writes `<tmp dir>/<name>` as an absolute, NUL-terminated path into `buf`.
pub fn tmpPath(tmp: *std.testing.TmpDir, buf: []u8, name: []const u8) ![:0]const u8 {
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(std.testing.io, &dir_buf);
    return std.mem.printSentinel(buf, "{s}/{s}", .{ dir_buf[0..len], name }, 0);
}

test "linked SQLite is new enough for json_group_array(... ORDER BY ...)" {
    var parts = std.mem.splitScalar(u8, version(), '.');
    const major = try std.fmt.parseInt(u32, parts.next().?, 10);
    const minor = try std.fmt.parseInt(u32, parts.next().?, 10);
    try std.testing.expect(major > 3 or (major == 3 and minor >= 44));
}

test "binds every parameter kind and reads text and integers back" {
    const db = try Db.open(":memory:", .read_write_create);
    defer db.close();
    const got = try db.queryText(std.testing.allocator, "SELECT json_array(?1, ?2, ?3, ?4)", &.{ .null, .{ .int = 7 }, .{ .float = -12.5 }, .{ .text = "Café" } });
    defer std.testing.allocator.free(got.?);
    try std.testing.expectEqualStrings("[null,7,-12.5,\"Café\"]", got.?);
    try std.testing.expectEqual(@as(?i64, 42), try db.queryInt("SELECT 40 + ?1", &.{.{ .int = 2 }}));
    try std.testing.expectEqual(@as(?i64, null), try db.queryInt("SELECT 1 WHERE 0", &.{}));
}

test "read-only connections refuse writes" {
    // The failure is expected; keep its warning out of the test output.
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try tmpPath(&tmp, &path_buf, "t.sqlite");

    const rw = try Db.open(path, .read_write_create);
    try rw.exec("CREATE TABLE t (x INTEGER); INSERT INTO t VALUES (1);");
    rw.close();

    const ro = try Db.open(path, .read_only);
    defer ro.close();
    try std.testing.expectEqual(@as(?i64, 1), try ro.queryInt("SELECT x FROM t", &.{}));
    try std.testing.expectError(error.SqliteExec, ro.exec("INSERT INTO t VALUES (2)"));
}

test "a file that is not a database fails on first query, not on open" {
    // The failure is expected; keep its warning out of the test output.
    std.testing.log_level = .err;
    defer std.testing.log_level = .warn;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "junk", .data = "\x0a\x00\x00\x00\x00\x00\x00\x00\x07Quicken: this stands in for an encrypted catalog, which is not an SQLite database at all." });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try tmpPath(&tmp, &path_buf, "junk");

    const db = try Db.open(path, .read_only);
    defer db.close();
    try std.testing.expectError(error.SqlitePrepare, db.queryInt("SELECT count(*) FROM sqlite_master", &.{}));
}

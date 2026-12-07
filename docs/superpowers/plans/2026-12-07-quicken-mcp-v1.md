# tp-quicken-mcp v1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A single Zig 0.17 binary, `tp_quicken_mcp`, that serves four read-only Quicken for Mac tools over MCP stdio: `list_accounts`, `list_categories`, `query_transactions`, `spending_by_category`.

**Architecture:** `main.zig` reads newline-delimited JSON-RPC from stdin. `mcp.zig` dispatches each message and records every `tools/call` in an audit log. `tools.zig` parses the arguments and runs one static SQL query per tool against a lazily opened, read-only SQLite connection (`quicken_db.zig`), which follows Quicken swapping its data file. SQLite's JSON functions build each result (`json_group_array(json_object(...))`), and list filters are bound as JSON arrays (`json_each(?)`), so no SQL is assembled at runtime.

**Tech Stack:** Zig 0.17.1, std only. SQLite ≥ 3.44, linked statically from Homebrew (`/opt/homebrew/opt/sqlite`) through hand-written `extern` declarations. No package dependencies.

**Spec:** `docs/adr/0001-native-read-only-quicken-mcp-v1.md`. Task 0 adds an amendment to it and a second ADR, `docs/adr/0002-audit-log-of-tool-calls.md`.

**Provenance.** Most of the plumbing is copied, with small changes, from the user's sibling projects in `../tp-things3-mcp` and `../tp-imap-mcp`. Each file says where it came from in its header comment. Every code block below was compiled and tested against Zig 0.17.1 and Homebrew SQLite 3.54.1 before this plan was written: 45 library tests, 1 executable test, 5 install-helper tests.

## Global Constraints

- Zig **0.17.1**. `build.zig.zon` keeps `.dependencies = .{}`. Don't add packages.
- SQLite is linked statically from `<sqlite-prefix>/lib/libsqlite3.a`, where `-Dsqlite-prefix` defaults to `/opt/homebrew/opt/sqlite`. It must be ≥ 3.44, and a test enforces this.
- Quicken's database is opened **only** with `SQLITE_OPEN_READONLY`. Nothing here writes to it. `.read_write_create` exists for test fixtures only.
- stdout carries JSON-RPC messages only. All diagnostics go to stderr through `std.log`.
- Messages returned to MCP clients never contain the Quicken file's path.
- No real financial data goes in the repo. Fixtures are synthetic. `config/mcp.json` holds the user's path and is git-ignored.
- **Git: the user runs every git command.** At each "Commit" step, stop, show the suggested conventional-commit message, and wait. Don't run `git` yourself.
- Run `zig fmt src tools build.zig` before each commit step. `zig fmt --check src tools build.zig` must be clean.
- Error-level logs fail Zig tests. Expected failures are logged at `warn`, and tests that trigger them set `std.testing.log_level = .err` (the tp-imap-mcp pattern).

## Review Focus

Most likely to bite a real user, though the ADR is silent on them. Each one has a test in the task that owns the code:

1. **A Quicken file name with spaces and an apostrophe** (like the user's own) must open. The fixture bundle is named `Pat's Test Finances.quicken`, so every test goes through such a path (Task 3).
2. **`QUICKEN_DB_PATH` with a trailing slash** (`…/X.quicken/`), which shell tab completion produces, must still find `data` (Task 3).
3. **Non-ASCII payees** (`Café`, Polish names) must match when typed as stored. Case folding is ASCII-only, a limitation that is pinned and documented rather than hidden (Task 5).
4. **Clients that send `arguments` as a string or array** must get "no arguments" handling rather than a crash or a protocol error (Task 7).
5. **A request line larger than the 64 KiB read buffer** must be read whole and answered. The `main` loop is not unit-tested, so Task 7 smoke-tests it with a 200 KB line.

One more finding: the `ping` handler copied from tp-things3-mcp answered `"result":[]`, because in Zig 0.17 an empty `.{}` serializes as an array, while MCP requires `{}`. Task 7 fixes it and adds a test. tp-things3-mcp has the same bug.

## File Structure

| File | Responsibility | Origin |
|---|---|---|
| `build.zig` | Static SQLite link; `test`, `run`, `clean`, `install-local`, `install-claude-{code,desktop}`, `install-chatgpt` steps | scaffold + tp-things3-mcp |
| `src/sqlite.zig` | `extern` declarations + `Db`/`Stmt`/`Param` wrapper | tp-things3-mcp, extended |
| `src/dates.zig` | `Date.parse`, Core Data day bounds | tp-things3-mcp `Date.parse` + new |
| `src/fixture.zig` | Synthetic Quicken DB and temp bundle for tests | new (modeled on dweekly's fixture) |
| `src/quicken_db.zig` | `Connection`: path resolution, lazy open, inode check, locked-file detection | new |
| `src/tools.zig` | `Tool` registry, `call`, error messages, `Args`, test helpers | tp-things3-mcp pattern |
| `src/tools/*.zig` | One tool each: description, JSON schema, SQL, handler, tests | new (SQL from dweekly, MIT) |
| `src/audit.zig` | JSON-Lines audit log, ADR 0002 | tp-things3-mcp / tp-imap-mcp |
| `src/mcp.zig` | JSON-RPC dispatch, `initialize`, `tools/list`, `tools/call`, `ping` | tp-things3-mcp |
| `src/main.zig` | `--db` / env, audit setup, stdin line loop | tp-things3-mcp |
| `src/root.zig` | Re-exports, test root | scaffold |
| `tools/mcp_config.zig` | Build-time helper that edits MCP client configs | tp-things3-mcp, verbatim except placeholder |
| `config/mcp.example.json` | Template for `config/mcp.json` (git-ignored) | new |

---

### Task 0: Record the decisions

ADR first, as the user works. Documentation only.

**Files:**
- Modify: `docs/adr/0001-native-read-only-quicken-mcp-v1.md` (append a section)
- Create: `docs/adr/0002-audit-log-of-tool-calls.md`
- Modify: `docs/adr/README.md` (index row)

- [ ] **Step 1: Append an amendment to ADR 0001.** Put it at the end of the file and change its Status line to `Accepted (amended 2026-12-07: reuse, JSON results, install targets)`:

```markdown
## Amendment (2026-12-07): reuse from sibling projects and query shape

Made while writing the implementation plan, after reading tp-things3-mcp and
tp-imap-mcp (same author, same toolchain):

- **Copied, not shared.** `src/sqlite.zig`, the MCP layer (`src/mcp.zig`),
  the stdin loop in `src/main.zig`, the forgiving argument parser (`Args`),
  `Date.parse`, the audit log (ADR 0002) and the install targets with
  `tools/mcp_config.zig` come from tp-things3-mcp, which got several of them
  from tp-imap-mcp. Each file names its origin. A shared Zig package would be
  a dependency, and is a separate decision if the copies drift.
- **Flat layout.** `src/*.zig` plus `src/tools/<tool>.zig`, not `src/mcp/` and
  `src/quicken/` folders.
- **Results built by SQLite.** Each tool is one static query ending in
  `json_group_array(json_object(...) ORDER BY ...)`. List filters are bound
  as JSON arrays and read with `json_each(?)`. No SQL is assembled at runtime,
  dates are formatted by `date(ts + 978307200, 'unixepoch')`, and amounts are
  `ROUND(x, 2)`. This needs SQLite ≥ 3.44, which a test enforces.
- **No entity cache.** `CategoryTag`'s `Z_ENT` is a subquery on `Z_PRIMARYKEY`
  in each query.
- **Literal text search.** `instr(lower(col), lower(?))` rather than `LIKE`,
  so `%` and `_` in user text are literal. Case folding is ASCII-only.
- **Forgiving arguments.** Numbers may arrive as strings, lists as JSON text
  or comma-separated strings, and empty strings count as absent (tp-things3-mcp
  behavior, learned from real clients).
- **Install targets.** `zig build install-claude-code` (and `-desktop`,
  `-chatgpt`, `install-local`) as in tp-things3-mcp. The registered entry
  comes from `config/mcp.json`, which holds the user's `QUICKEN_DB_PATH` and is
  git-ignored. `config/mcp.example.json` is committed.
- **Audit log** of every tool call: see ADR 0002.
```

- [ ] **Step 2: Create `docs/adr/0002-audit-log-of-tool-calls.md`:**

```markdown
# 2. Keep a local audit log of every tool call

- **Date:** 2026-12-07
- **Status:** Accepted

## Context

The sibling servers keep a record of every tool call (tp-imap-mcp ADR 0023,
tp-things3-mcp ADR 0002), because the MCP client's transcript belongs to the
client, can be summarized away, and does not exist for other clients. This
server only reads, but it reads financial data, and the user wants the same
answer to "what did the MCP look at, and when?".

Options considered:

- **No log.** Nothing changes Quicken, so there is nothing to undo. Rejected
  for parity with the siblings and to keep a record of access.
- **Log results too.** That would copy balances, payees and amounts into a
  second file. Rejected.
- **Log every tool call with its arguments and the result's size.** Chosen.
- **Log to stderr.** Shared with other diagnostics and often discarded by MCP
  clients. Rejected.

## Decision

- Every `tools/call` with a tool name, unknown tools included, appends one JSON
  line to `$XDG_STATE_HOME/tp-quicken-mcp/audit.log`, falling back to
  `$HOME/.local/state/tp-quicken-mcp/audit.log`. A relative
  `XDG_STATE_HOME` is ignored, per the XDG spec. The directory is created with
  mode `0700` and the file with `0600`. Other requests (`initialize`, `ping`,
  `tools/list`) are not logged.
- A line holds the UTC timestamp, tool, arguments, outcome (`ok` /
  `invalid_params` / `tool_error` with its message), duration in ms, and for
  `ok` the result as `{"bytes": n, "items": rows}`, never its content.
- Arguments are logged in full (payee and text searches, account names,
  amounts and dates) because the file is local and owner-only. Arrays over 10
  items become `{"count", "first"}`, and strings over 512 bytes are cut.
- The log rotates at 10 MB, keeping `audit.log.1` and `audit.log.2`.
- Writing is best effort. A log problem never fails a tool call, and the first
  failure is reported once on stderr.
- On by default. `TP_QUICKEN_MCP_AUDIT=0` (or `false`/`no`) turns it off, and
  `TP_QUICKEN_MCP_AUDIT_FILE` (an absolute path) moves it. The startup line on
  stderr shows the path or `off`.

## Consequences

- `grep` over one file shows every query the server answered and when.
- Search terms and account names are stored at rest, owner-only, bounded at
  about 30 MB.
- The format is JSON Lines, and the same as the siblings' apart from the
  `account` field, which only tp-imap-mcp has. Changes should add fields
  rather than rename them.
```

- [ ] **Step 3: Add the row to `docs/adr/README.md`'s index table:**

```markdown
| [0002](0002-audit-log-of-tool-calls.md) | Keep a local audit log of every tool call | Accepted |
```

and change row 0001's status to `Accepted (amended)`.

- [ ] **Commit (the user runs git).** Stop and ask the user to commit. Suggested:

```bash
git add docs/adr
git commit -m "docs(adr): amend 0001 with reuse and query shape, add 0002 audit log"
```

---

### Task 1: Link SQLite and wrap it

**Files:**
- Modify: `build.zig` (library module)
- Create: `src/sqlite.zig`
- Modify: `src/root.zig` (replace scaffold)

**Interfaces:**
- Produces: `sqlite.Db.open(path: [:0]const u8, mode: Mode) Error!Db`, `Mode = enum { read_only, read_write_create }`, `Db.close()`, `Db.exec(sql: [:0]const u8) Error!void`, `Db.prepare(sql) Error!Stmt`, `Db.queryText(gpa, sql, params: []const Param) (Error||OOM)!?[]const u8` (copied into `gpa`), `Db.queryInt(sql, params) Error!?i64`, `Param = union(enum) { null, int: i64, float: f64, text: []const u8 }`, `sqlite.version() []const u8`, `Error = error{ SqliteOpen, SqlitePrepare, SqliteBind, SqliteStep, SqliteExec }`. Test helper `sqlite.tmpPath(tmp: *std.testing.TmpDir, buf: []u8, name) ![:0]const u8`.

- [ ] **Step 1: Link SQLite into the library module.** In `build.zig`, replace the `const mod = b.addModule(...)` statement with:

```zig
    // SQLite is linked statically from Homebrew (ADR 0001), so the built
    // binary needs neither Homebrew nor a matching system library at runtime.
    const sqlite_prefix = b.option(
        []const u8,
        "sqlite-prefix",
        "Prefix of the SQLite install to link statically (default: /opt/homebrew/opt/sqlite)",
    ) orelse "/opt/homebrew/opt/sqlite";

    const mod = b.addModule("tp_quicken_mcp", .{
        // The root source file is the "entry point" of this module. Users of
        // this module will only be able to access public declarations contained
        // in this file, which means that if you have declarations that you
        // intend to expose to consumers that were defined in other files part
        // of this module, you will have to make sure to re-export them from
        // the root file.
        .root_source_file = b.path("src/root.zig"),
        // Later on we'll use this module as the root module of a test executable
        // which requires us to specify a target.
        .target = target,
        .link_libc = true,
    });
    mod.addObjectFile(.{ .cwd_relative = b.pathJoin(&.{ sqlite_prefix, "lib", "libsqlite3.a" }) });

    // Here we define an executable. An executable needs to have a root module
    // which needs to expose a `main` function. While we could add a main function
    // to the module defined above, it's sometimes preferable to split business
    // logic and the CLI into two separate modules.
    //
    // If your goal is to create a Zig library for others to use, consider if
    // it might benefit from also exposing a CLI tool. A parser library for a
    // data serialization format could also bundle a CLI syntax checker, for example.
    //
    // If instead your goal is to create an executable, consider if users might
    // be interested in also being able to embed the core functionality of your
    // program in their own executable in order to avoid the overhead involved in
    // subprocessing your CLI tool.
    //
    // If neither case applies to you, feel free to delete the declaration you
    // don't need and to put everything under a single module.
```

Statically linking `libsqlite3.a` needs nothing beyond libSystem. `otool -L zig-out/bin/tp_quicken_mcp` should list only `/usr/lib/libSystem.B.dylib`.

- [ ] **Step 2: Replace `src/root.zig`.** The scaffold's `add` and its test are removed. `printAnotherMessage` stays until Task 7, because the scaffold `main.zig` still calls it:

```zig
//! tp-quicken-mcp: a read-only MCP server for Quicken for Mac (ADR 0001).

const std = @import("std");
const Io = std.Io;

pub const sqlite = @import("sqlite.zig");

/// Scaffold placeholder still used by the scaffold main.zig; removed in Task 7.
pub fn printAnotherMessage(writer: *Io.Writer) Io.Writer.Error!void {
    try writer.print("Run `zig build test` to run the tests.\n", .{});
}

test {
    std.testing.refAllDecls(@This());
}
```

- [ ] **Step 3: Write the failing tests** in `src/sqlite.zig`. Create the file with the tests first. The implementation goes above them in step 5.

```zig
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
```

- [ ] **Step 4: Run them and see them fail**

Run: `zig test src/root.zig -lc /opt/homebrew/opt/sqlite/lib/libsqlite3.a --test-filter "binds every parameter kind"`
Expected: a compile error (`use of undeclared identifier 'Db'`).

- [ ] **Step 5: Implement.** Put this above the tests in `src/sqlite.zig`:

```zig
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

pub const Error = error{ SqliteOpen, SqlitePrepare, SqliteBind, SqliteStep, SqliteExec };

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
        if (sqlite3_prepare_v2(db.handle, sql.ptr, @intCast(sql.len), &stmt, null) != SQLITE_OK) {
            log.warn("sqlite prepare failed: {s}", .{sqlite3_errmsg(db.handle)});
            return error.SqlitePrepare;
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
            else => {
                log.warn("sqlite step failed: {s}", .{sqlite3_errmsg(stmt.db)});
                return error.SqliteStep;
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
```

- [ ] **Step 6: Run the tests and see them pass**

Run: `zig build test --summary all`
Expected: `test success`, with every test passing and no leaks reported.

- [ ] **Commit (the user runs git).** Stop and ask the user to commit. Suggested:

```bash
git add build.zig src/root.zig src/sqlite.zig
git commit -m "feat(sqlite): link Homebrew SQLite statically and add a thin wrapper"
```

---

### Task 2: Calendar dates and Core Data bounds

**Files:**
- Create: `src/dates.zig`
- Modify: `src/root.zig`: add `pub const dates = @import("dates.zig");` after the `sqlite` line

**Interfaces:**
- Produces: `dates.Date{ year: u16, month: u4, day: u5 }`, `Date.parse(s) ?Date` (strict `YYYY-MM-DD`), `Date.startOfDay() i64` (Core Data seconds at UTC midnight), `Date.endOfDayExclusive() i64` (the next midnight), `dates.core_data_epoch_offset = 978307200`.

- [ ] **Step 1: Write the failing tests** in `src/dates.zig`. Create the file with the tests first. The implementation goes above them in step 3.

```zig
test "parse accepts real dates only" {
    try std.testing.expectEqual(Date{ .year = 2024, .month = 2, .day = 29 }, Date.parse("2024-02-29").?);
    try std.testing.expectEqual(@as(?Date, null), Date.parse("2023-02-29"));
    try std.testing.expectEqual(@as(?Date, null), Date.parse("2024-13-01"));
    try std.testing.expectEqual(@as(?Date, null), Date.parse("2024-00-10"));
    try std.testing.expectEqual(@as(?Date, null), Date.parse("2024-1-5"));
    try std.testing.expectEqual(@as(?Date, null), Date.parse("2024-01-15T00:00:00Z"));
    try std.testing.expectEqual(@as(?Date, null), Date.parse("last month"));
}

test "Core Data bounds" {
    try std.testing.expectEqual(@as(i64, 0), Date.parse("2001-01-01").?.startOfDay());
    try std.testing.expectEqual(@as(i64, -86400), Date.parse("2000-12-31").?.startOfDay());
    // 2024-01-15T00:00:00Z is Unix 1705276800.
    try std.testing.expectEqual(@as(i64, 1705276800 - core_data_epoch_offset), Date.parse("2024-01-15").?.startOfDay());
    // An inclusive end date runs up to, not including, the next midnight.
    try std.testing.expectEqual(Date.parse("2024-03-01").?.startOfDay(), Date.parse("2024-02-29").?.endOfDayExclusive());
    try std.testing.expectEqual(Date.parse("2025-01-01").?.startOfDay(), Date.parse("2024-12-31").?.endOfDayExclusive());
}
```

- [ ] **Step 2: Run them and see them fail**

Run: `zig test src/root.zig -lc /opt/homebrew/opt/sqlite/lib/libsqlite3.a --test-filter "Core Data bounds"`
Expected: a compile error (`use of undeclared identifier 'Date'`).

- [ ] **Step 3: Implement.** Put this above the tests in `src/dates.zig`:

```zig
//! Calendar dates and Core Data timestamps. Core Data stores times as
//! seconds since 2001-01-01 00:00:00 UTC; like the reference server, day
//! boundaries are taken in UTC. `Date.parse` comes from tp-things3-mcp.

const std = @import("std");

/// Seconds between the Unix epoch and the Core Data reference date.
pub const core_data_epoch_offset: i64 = 978307200;

const seconds_per_day: i64 = 86400;

pub const Date = struct {
    year: u16,
    month: u4,
    day: u5,

    /// Strict "YYYY-MM-DD" with calendar validation.
    pub fn parse(s: []const u8) ?Date {
        if (s.len != 10 or s[4] != '-' or s[7] != '-') return null;
        const year = std.fmt.parseInt(u16, s[0..4], 10) catch return null;
        const month = std.fmt.parseInt(u4, s[5..7], 10) catch return null;
        const day = std.fmt.parseInt(u5, s[8..10], 10) catch return null;
        if (month < 1 or month > 12 or day < 1) return null;
        if (day > std.time.epoch.getDaysInMonth(year, @fromBackingInt(@intCast(month)))) return null;
        return .{ .year = year, .month = month, .day = day };
    }

    /// Core Data timestamp of this date's midnight (UTC): the inclusive lower
    /// bound for "on or after this date".
    pub fn startOfDay(d: Date) i64 {
        return daysFromCivil(d.year, d.month, d.day) * seconds_per_day - core_data_epoch_offset;
    }

    /// Core Data timestamp of the next day's midnight: the exclusive upper
    /// bound for "on or before this date".
    pub fn endOfDayExclusive(d: Date) i64 {
        return d.startOfDay() + seconds_per_day;
    }
};

/// Days since 1970-01-01 in the proleptic Gregorian calendar
/// (Howard Hinnant's days_from_civil).
fn daysFromCivil(year: u16, month: u4, day: u5) i64 {
    const m: i64 = month;
    const y: i64 = @as(i64, year) - @intFromBool(m <= 2);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = @mod(m + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + @as(i64, day) - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `zig build test --summary all`
Expected: `test success`, with every test passing and no leaks reported.

- [ ] **Commit (the user runs git).** Stop and ask the user to commit. Suggested:

```bash
git add src/dates.zig src/root.zig
git commit -m "feat(dates): parse ISO dates and compute Core Data day bounds"
```

---

### Task 3: Test fixture and the Quicken connection

**Files:**
- Create: `src/fixture.zig`, `src/quicken_db.zig`
- Modify: `src/root.zig`: add `pub const quicken_db = @import("quicken_db.zig");`, and put `_ = @import("fixture.zig");` inside the `test { }` block. The fixture is test-only, so it is not re-exported.

**Interfaces:**
- Consumes: `sqlite.Db`, `sqlite.Param`.
- Produces: `fixture.TempBundle.create(gpa, kind: fixture.Kind) !TempBundle` with `.bundle_path`, `.data_path` (`[:0]const u8`), `.tmp`, `.replace(kind)` and `.deinit(gpa)`. `fixture.Kind = enum { unlocked, locked_stub }`. `fixture.bundle_name`. `quicken_db.Connection{ io, gpa, configured_path: ?[]const u8 }` with `.get() !sqlite.Db` and `.deinit()`. `quicken_db.Error = error{ NoDatabaseConfigured, DatabaseNotFound, DatabaseUnreadable, QuickenNotRunning }`.

The fixture's Core Data timestamps are listed in its header comment. `2024-01-31 23:00` and `2024-02-01 00:00` sit on either side of the inclusive end-date boundary.

- [ ] **Step 1: Create `src/fixture.zig`.** It is test infrastructure and is exercised by its own test and by every later task:

```zig
//! A synthetic, Quicken-shaped database for tests. Only the tables and
//! columns the tools read, with the edge cases they must handle: splits, a
//! transfer, a report-excluded row, an uncategorized split, a missing posted
//! date and both sides of a month boundary. Modeled on the fixture in
//! dweekly/quicken-mac-mcp (MIT). No real financial data.

const std = @import("std");
const sqlite = @import("sqlite.zig");

/// Core Data timestamps used below (seconds since 2001-01-01 UTC):
///   726969600 = 2024-01-15   727401600 = 2024-01-20   727574400 = 2024-01-22
///   728352000 = 2024-01-31   728434800 = 2024-01-31 23:00
///   728438400 = 2024-02-01
pub const unlocked_sql =
    \\CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
    \\INSERT INTO Z_PRIMARYKEY VALUES (16, 'CashFlowTransactionEntry', 0, 0), (76, 'CategoryTag', 75, 0), (77, 'UserTag', 75, 0);
    \\
    \\CREATE TABLE ZACCOUNT (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZACTIVE INTEGER, ZCLOSED INTEGER,
    \\  ZONLINEBANKINGLEDGERBALANCEDATE TIMESTAMP, ZONLINEBANKINGLEDGERBALANCEAMOUNT DECIMAL,
    \\  ZNAME VARCHAR, ZTYPENAME VARCHAR);
    \\INSERT INTO ZACCOUNT VALUES
    \\  (1, 1, 1, 0, 728352000, 1234.56, 'Everyday Checking', 'CHECKING'),
    \\  (2, 1, 1, 0, NULL, NULL, 'Rewards Card', 'CREDITCARD'),
    \\  (3, 1, 0, 1, NULL, NULL, 'Old Savings', 'SAVINGS');
    \\
    \\CREATE TABLE ZTAG (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZTYPE INTEGER, ZPARENTCATEGORY INTEGER,
    \\  ZINTERNALNAME VARCHAR, ZNAME VARCHAR);
    \\INSERT INTO ZTAG VALUES
    \\  (10, 76, 1, NULL, 'food', 'Food & Dining'),
    \\  (11, 76, 1, 10, 'groceries', 'Groceries'),
    \\  (12, 76, 1, 10, 'restaurants', 'Restaurants'),
    \\  (13, 76, 2, NULL, 'salary', 'Salary'),
    \\  (14, 77, NULL, NULL, NULL, 'vacation');
    \\
    \\CREATE TABLE ZUSERPAYEE (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZINTERNALNAME VARCHAR, ZNAME VARCHAR);
    \\INSERT INTO ZUSERPAYEE VALUES (20, 1, NULL, 'Whole Foods'), (21, 1, NULL, 'Café Luna'),
    \\  (22, 1, NULL, 'ACME Corp'), (23, 1, NULL, 'Transfer to Savings');
    \\
    \\CREATE TABLE ZTRANSACTION (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZEXCLUDEFROMREPORTS INTEGER,
    \\  ZACCOUNT INTEGER, ZSENDACCOUNT INTEGER, ZTARGETACCOUNT INTEGER, ZUSERPAYEE INTEGER,
    \\  ZENTEREDDATE TIMESTAMP, ZPOSTEDDATE TIMESTAMP, ZNOTE VARCHAR);
    \\INSERT INTO ZTRANSACTION VALUES
    \\  (100, 1, 0, 1, NULL, NULL, 20, 726969600, 726969600, 'weekly shop'),
    \\  (101, 1, 0, 2, NULL, NULL, 21, 728434800, 728434800, NULL),
    \\  (102, 1, 0, 1, NULL, NULL, 22, 726969600, 726969600, 'January pay'),
    \\  (103, 1, 0, 1, NULL, 3, 23, 727401600, 727401600, NULL),
    \\  (104, 1, NULL, 2, NULL, NULL, 20, 727401600, NULL, NULL),
    \\  (105, 1, 1, 1, NULL, NULL, 21, 727574400, 727574400, NULL),
    \\  (106, 1, 0, 1, NULL, NULL, 20, 728438400, 728438400, NULL);
    \\
    \\CREATE TABLE ZCASHFLOWTRANSACTIONENTRY (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZCATEGORYTAG INTEGER,
    \\  ZPARENT INTEGER, ZAMOUNT DECIMAL, ZNOTE VARCHAR, ZTRANSFER VARCHAR);
    \\INSERT INTO ZCASHFLOWTRANSACTIONENTRY VALUES
    \\  (1000, 16, 11, 100, -80.0, NULL, NULL),
    \\  (1001, 16, 12, 100, -20.0, 'coffee beans', NULL),
    \\  (1002, 16, 12, 101, -45.5, NULL, ''),
    \\  (1003, 16, 13, 102, 3000.0, NULL, NULL),
    \\  (1004, 16, NULL, 103, -500.0, NULL, NULL),
    \\  (1005, 16, NULL, 104, -12.25, NULL, NULL),
    \\  (1006, 16, 12, 105, -30.0, NULL, NULL),
    \\  (1007, 16, 11, 106, -60.0, NULL, NULL);
;

/// What `<bundle>/data` holds while Quicken is closed: Core Data metadata
/// only, no ZACCOUNT.
pub const locked_stub_sql =
    \\CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
    \\CREATE TABLE Z_METADATA (Z_VERSION INTEGER PRIMARY KEY, Z_UUID VARCHAR(255), Z_PLIST BLOB);
;

pub const Kind = enum { unlocked, locked_stub };

/// Spaces and an apostrophe, like real Quicken file names.
pub const bundle_name = "Pat's Test Finances.quicken";

/// A `<bundle_name>/data` bundle in a temporary directory.
pub const TempBundle = struct {
    tmp: std.testing.TmpDir,
    /// Absolute path of the bundle directory.
    bundle_path: [:0]const u8,
    /// Absolute path of its `data` file.
    data_path: [:0]const u8,

    pub fn create(gpa: std.mem.Allocator, kind: Kind) !TempBundle {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        try tmp.dir.createDir(std.testing.io, bundle_name, .default_dir);

        var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
        const dir_len = try tmp.dir.realPath(std.testing.io, &dir_buf);
        const bundle_path = try std.fs.path.joinZ(gpa, &.{ dir_buf[0..dir_len], bundle_name });
        errdefer gpa.free(bundle_path);
        const data_path = try std.fs.path.joinZ(gpa, &.{ bundle_path, "data" });
        errdefer gpa.free(data_path);

        try write(data_path, kind);
        return .{ .tmp = tmp, .bundle_path = bundle_path, .data_path = data_path };
    }

    /// Replaces `data` with a new file, as Quicken does when it opens or
    /// closes a document. The new file has a new inode.
    pub fn replace(b: *TempBundle, kind: Kind) !void {
        try b.tmp.dir.deleteFile(std.testing.io, bundle_name ++ "/data");
        try write(b.data_path, kind);
    }

    pub fn deinit(b: *TempBundle, gpa: std.mem.Allocator) void {
        gpa.free(b.data_path);
        gpa.free(b.bundle_path);
        b.tmp.cleanup();
    }

    fn write(path: [:0]const u8, kind: Kind) !void {
        const db = try sqlite.Db.open(path, .read_write_create);
        defer db.close();
        try db.exec(switch (kind) {
            .unlocked => unlocked_sql,
            .locked_stub => locked_stub_sql,
        });
    }
};

test "fixture builds both shapes" {
    var unlocked = try TempBundle.create(std.testing.allocator, .unlocked);
    defer unlocked.deinit(std.testing.allocator);
    const db = try sqlite.Db.open(unlocked.data_path, .read_only);
    defer db.close();
    try std.testing.expectEqual(@as(?i64, 8), try db.queryInt("SELECT count(*) FROM ZCASHFLOWTRANSACTIONENTRY", &.{}));

    var stub = try TempBundle.create(std.testing.allocator, .locked_stub);
    defer stub.deinit(std.testing.allocator);
}
```

- [ ] **Step 2: Write the failing tests** in `src/quicken_db.zig`. Create the file with the tests first. The implementation goes above them in step 4.

```zig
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
        try std.testing.expectEqual(@as(?i64, 3), try db.queryInt("SELECT count(*) FROM ZACCOUNT", &.{}));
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
    try std.testing.expectEqual(@as(?i64, 3), try db.queryInt("SELECT count(*) FROM ZACCOUNT", &.{}));

    try bundle.tmp.dir.deleteFile(std.testing.io, fixture.bundle_name ++ "/data");
    try std.testing.expectError(error.DatabaseNotFound, c.get());
}
```

- [ ] **Step 3: Run them and see them fail**

Run: `zig test src/root.zig -lc /opt/homebrew/opt/sqlite/lib/libsqlite3.a --test-filter "follows Quicken closing"`
Expected: a compile error (`use of undeclared identifier 'Connection'`).

- [ ] **Step 4: Implement.** Put this above the tests in `src/quicken_db.zig`:

```zig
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
};

pub const Connection = struct {
    io: Io,
    gpa: Allocator,
    /// The user's setting: a `.quicken` bundle or its `data` file.
    configured_path: ?[]const u8,
    data_path: ?[:0]u8 = null,
    db: ?sqlite.Db = null,
    inode: Io.File.INode = undefined,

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
        if (c.db != null and stat.inode != c.inode) c.close();
        if (c.db) |db| return db;

        const db = sqlite.Db.open(path, .read_only) catch return error.DatabaseUnreadable;
        if (!hasQuickenData(db)) {
            db.close();
            return error.QuickenNotRunning;
        }
        c.db = db;
        c.inode = stat.inode;
        return db;
    }

    fn close(c: *Connection) void {
        if (c.db) |db| db.close();
        c.db = null;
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
fn hasQuickenData(db: sqlite.Db) bool {
    const n = db.queryInt("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'ZACCOUNT'", &.{}) catch return false;
    return (n orelse 0) > 0;
}
```

- [ ] **Step 5: Run the tests and see them pass**

Run: `zig build test --summary all`
Expected: `test success`, with every test passing and no leaks reported.

- [ ] **Commit (the user runs git).** Stop and ask the user to commit. Suggested:

```bash
git add src/fixture.zig src/quicken_db.zig src/root.zig
git commit -m "feat(db): open the Quicken file lazily and detect when it is locked"
```

---

### Task 4: Tool registry, `list_accounts`, `list_categories`

**Files:**
- Create: `src/tools.zig`, `src/tools/list_accounts.zig`, `src/tools/list_categories.zig`
- Modify: `src/root.zig`: add `pub const tools = @import("tools.zig");`

**Interfaces:**
- Consumes: `quicken_db.Connection`, `dates.Date`, `sqlite.Param`, `fixture.TempBundle`.
- Produces: `tools.Tool{ name, description, input_schema: []const u8 (JSON), handler }`, `tools.all`, `tools.find(name)`, `tools.call(conn, arena, name, arguments: ?json.Value, out: *Writer) !?Result` (null means an unknown tool), `tools.Result = enum { ok, failed }`, `tools.Connection` (re-export), `tools.queryJson(conn, arena, sql, params) ![]const u8`, `tools.Args` with `string`, `int`, `number`, `stringList`, `jsonList`, `date`, `requiredDate`, `choice(E, name)` and `fail`. Test helpers: `tools.TestRun.init(kind) !*TestRun` with `.conn`, `.invoke(tool, json_args) !struct { Result, []const u8 }`, `.rows(tool, json_args) ![]const json.Value` and `.deinit()`, plus `tools.expectField(row, name, expected)`.

At this stage `all` registers two tools. Task 5 adds the other two.

- [ ] **Step 1: Write the failing tests** in `src/tools.zig`. Create the file with the tests first. The implementation goes above them in step 3.

```zig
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

    const args = try json.parseFromSliceLeaky(json.Value, arena, "{\"type\":\"transfer\"}", .{});
    try std.testing.expectEqual(Result.failed, (try call(&conn, arena, "list_categories", args, &out.writer)).?);
    try std.testing.expectEqualStrings("Error: 'type' must be one of: expense, income; got 'transfer'", out.written());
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

test "unknown tools return null" {
    var conn: Connection = .{ .io = std.testing.io, .gpa = std.testing.allocator, .configured_path = null };
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try std.testing.expectEqual(@as(?Result, null), try call(&conn, std.testing.allocator, "nope", null, &out.writer));
}

test {
    _ = @import("tools/list_accounts.zig");
    _ = @import("tools/list_categories.zig");
}
```

- [ ] **Step 2: Run them and see them fail**

Run: `zig test src/root.zig -lc /opt/homebrew/opt/sqlite/lib/libsqlite3.a --test-filter "every input schema"`
Expected: a compile error (`use of undeclared identifier 'Result'`).

- [ ] **Step 3: Implement.** Put this above the tests in `src/tools.zig`:

```zig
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
};

/// Runs the named tool. Its JSON result, or an error message, goes to `out`;
/// returns null for an unknown tool.
pub fn call(conn: *Connection, arena: Allocator, name: []const u8, arguments: ?json.Value, out: *Writer) !?Result {
    const tool = find(name) orelse return null;
    var args: Args = .{ .arena = arena, .map = if (arguments) |a| switch (a) {
        .object => |o| o,
        else => null,
    } else null };
    const text = tool.handler(conn, arena, &args) catch |err| {
        try out.writeAll("Error: ");
        switch (err) {
            error.InvalidArgument => try out.writeAll(args.problem),
            error.NoDatabaseConfigured => try out.writeAll("no Quicken file is configured. Set QUICKEN_DB_PATH (or pass --db) to your .quicken file."),
            error.DatabaseNotFound => try out.writeAll("the configured Quicken file was not found. Check QUICKEN_DB_PATH."),
            error.DatabaseUnreadable => try out.writeAll("the configured Quicken file could not be opened."),
            error.QuickenNotRunning => try out.writeAll("the Quicken data is locked. Open this file in Quicken for Mac, then try again."),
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

pub fn find(name: []const u8) ?*const Tool {
    for (&all) |*tool| {
        if (std.mem.eql(u8, tool.name, name)) return tool;
    }
    return null;
}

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

    pub fn string(a: *Args, name: []const u8) !?[]const u8 {
        const v = a.get(name) orelse return null;
        return switch (v) {
            .string => |s| if (s.len == 0) null else s,
            else => a.fail("'{s}' must be a string", .{name}),
        };
    }

    pub fn int(a: *Args, name: []const u8, default: i64) !i64 {
        const v = a.get(name) orelse return default;
        return switch (v) {
            .integer => |i| i,
            .float => |f| if (@round(f) == f) @trunc(f) else a.fail("'{s}' must be an integer", .{name}),
            .string => |s| std.fmt.parseInt(i64, std.mem.trim(u8, s, " "), 10) catch a.fail("'{s}' must be an integer", .{name}),
            else => a.fail("'{s}' must be an integer", .{name}),
        };
    }

    pub fn number(a: *Args, name: []const u8) !?f64 {
        const v = a.get(name) orelse return null;
        return switch (v) {
            .integer => |i| @floatFromInt(i),
            .float => |f| f,
            .string => |s| if (s.len == 0) null else std.fmt.parseFloat(f64, std.mem.trim(u8, s, " ")) catch a.fail("'{s}' must be a number", .{name}),
            else => a.fail("'{s}' must be a number", .{name}),
        };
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
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `zig build test --summary all`
Expected: `test success`, with every test passing and no leaks reported.

- [ ] **Step 5: Write the failing `list_accounts` and `list_categories` tests.** Create `src/tools/list_accounts.zig` with the tests below, then add the implementation above them in Step 7:

```zig
test "lists accounts with institution balances" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_accounts", "{}");
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try tools.expectField(rows[0], "name", "Everyday Checking");
    try tools.expectField(rows[0], "active", true);
    try tools.expectField(rows[0], "closed", false);
    try tools.expectField(rows[0], "institution_balance", 1234.56);
    try tools.expectField(rows[0], "balance_as_of", "2024-01-31");
    try tools.expectField(rows[1], "name", "Old Savings");
    try tools.expectField(rows[1], "closed", true);
    try tools.expectField(rows[2], "institution_balance", null);
    try tools.expectField(rows[2], "balance_as_of", null);
}

test "filters by account type, ignoring case" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("list_accounts", "{\"account_type\":\"creditCard\"}");
    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try tools.expectField(rows[0], "name", "Rewards Card");
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("list_accounts", "{\"account_type\":\"brokerage\"}")).len);
}
```

and `src/tools/list_categories.zig`:

```zig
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
```

- [ ] **Step 6: Run them and see them fail**

Run: `zig build test --summary all`
Expected: compile errors in both files (`use of undeclared identifier 'tool'` from `tools.zig`'s `all`).

- [ ] **Step 7: Implement both tools** above their tests. `src/tools/list_accounts.zig`:

```zig
//! list_accounts: every account, with the balance the bank last reported.
//! The balance is never derived from transaction sums (see dweekly's
//! references/balances.md): manual accounts get null.

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "list_accounts",
    .description = "List Quicken accounts with name, type, active/closed status, and the institution-reported " ++
        "balance with its as-of date (null for accounts not connected to a bank). Optionally filter by account type.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"account_type":{"type":"string","description":"Account type, case-insensitive: CHECKING, SAVINGS, CREDITCARD, INVESTMENT, ..."}
    \\}}
    ,
    .handler = run,
};

const sql =
    \\SELECT json_group_array(json_object(
    \\  'id', a.Z_PK,
    \\  'name', a.ZNAME,
    \\  'type', a.ZTYPENAME,
    \\  'active', json(CASE WHEN a.ZACTIVE = 1 THEN 'true' ELSE 'false' END),
    \\  'closed', json(CASE WHEN a.ZCLOSED = 1 THEN 'true' ELSE 'false' END),
    \\  'institution_balance', ROUND(a.ZONLINEBANKINGLEDGERBALANCEAMOUNT, 2),
    \\  'balance_as_of', date(a.ZONLINEBANKINGLEDGERBALANCEDATE + 978307200, 'unixepoch')
    \\) ORDER BY a.ZNAME, a.Z_PK)
    \\FROM ZACCOUNT a
    \\WHERE ?1 IS NULL OR UPPER(a.ZTYPENAME) = UPPER(?1)
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const account_type = try args.string("account_type");
    return tools.queryJson(conn, arena, sql, &.{if (account_type) |t| .{ .text = t } else .null});
}
```

`src/tools/list_categories.zig`:

```zig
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
```

- [ ] **Step 8: Run the tests and see them pass**

Run: `zig build test --summary all`
Expected: `test success`.

- [ ] **Commit (the user runs git).** Stop and ask the user to commit. Suggested:

```bash
git add src/tools.zig src/tools/list_accounts.zig src/tools/list_categories.zig src/root.zig
git commit -m "feat(tools): add the tool registry, list_accounts and list_categories"
```

---

### Task 5: `query_transactions` and `spending_by_category`

**Files:**
- Create: `src/tools/query_transactions.zig`, `src/tools/spending_by_category.zig`
- Modify: `src/tools.zig` (register both, test-import both, point the argument-error test at `query_transactions`)

**Interfaces:**
- Consumes: everything from Task 4.
- Produces: the two remaining tools, registered in `tools.all`.

- [ ] **Step 1: Register the tools.** In `src/tools.zig`, extend `all`:

```zig
pub const all = [_]Tool{
    @import("tools/list_accounts.zig").tool,
    @import("tools/list_categories.zig").tool,
    @import("tools/query_transactions.zig").tool,
    @import("tools/spending_by_category.zig").tool,
};
```

and the last test block:

```zig
test {
    _ = @import("tools/list_accounts.zig");
    _ = @import("tools/list_categories.zig");
    _ = @import("tools/query_transactions.zig");
    _ = @import("tools/spending_by_category.zig");
}
```

Then, in the test `"argument errors are reported before the database is touched"`, replace its last three lines with the `query_transactions` version, which checks date validation:

```zig
    const args = try json.parseFromSliceLeaky(json.Value, arena, "{\"start_date\":\"2024-13-01\"}", .{});
    try std.testing.expectEqual(Result.failed, (try call(&conn, arena, "query_transactions", args, &out.writer)).?);
    try std.testing.expectEqualStrings("Error: 'start_date' must be a date in YYYY-MM-DD format, got '2024-13-01'", out.written());
```

- [ ] **Step 2: Write the failing tests.** Create `src/tools/query_transactions.zig` with:

```zig
fn transactionIds(rows: []const std.json.Value, buf: []i64) []const i64 {
    for (rows, 0..) |row, i| buf[i] = row.object.get("transaction_id").?.integer;
    return buf[0..rows.len];
}

test "returns one row per split, newest first" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("query_transactions", "{}");
    var buf: [16]i64 = undefined;
    try std.testing.expectEqualSlices(i64, &.{ 106, 101, 105, 104, 103, 102, 100, 100 }, transactionIds(rows, &buf));
    try tools.expectField(rows[6], "category", "Groceries");
    try tools.expectField(rows[6], "parent_category", "Food & Dining");
    try tools.expectField(rows[6], "note", "weekly shop");
    try tools.expectField(rows[7], "split_note", "coffee beans");
    try tools.expectField(rows[7], "amount", -20.0);
}

test "dates are inclusive and fall back to the entered date" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("query_transactions", "{\"start_date\":\"2024-01-20\",\"end_date\":\"2024-01-31\"}");
    var buf: [16]i64 = undefined;
    // 101 is at 23:00 on the end date; 106 is the next midnight.
    try std.testing.expectEqualSlices(i64, &.{ 101, 105, 104, 103 }, transactionIds(rows, &buf));
    try tools.expectField(rows[2], "posted_date", "2024-01-20");
}

test "filters by account, amount, payee, category and text" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    var buf: [16]i64 = undefined;
    try std.testing.expectEqualSlices(i64, &.{ 101, 104 }, transactionIds(try t.rows("query_transactions", "{\"account_names\":[\"Rewards Card\"]}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 101, 104 }, transactionIds(try t.rows("query_transactions", "{\"account_types\":\"creditcard\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 106, 101, 103, 100 }, transactionIds(try t.rows("query_transactions", "{\"max_amount\":-45.5}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{102}, transactionIds(try t.rows("query_transactions", "{\"min_amount\":\"0\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 101, 105 }, transactionIds(try t.rows("query_transactions", "{\"payee_search\":\"LUNA\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 106, 101, 105, 100, 100 }, transactionIds(try t.rows("query_transactions", "{\"category\":\"food\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{100}, transactionIds(try t.rows("query_transactions", "{\"text\":\"Coffee\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 100, 100 }, transactionIds(try t.rows("query_transactions", "{\"text\":\"weekly\"}"), &buf));
}

test "non-ASCII search text matches as written; case folding is ASCII-only" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    var buf: [16]i64 = undefined;
    try std.testing.expectEqualSlices(i64, &.{ 101, 105 }, transactionIds(try t.rows("query_transactions", "{\"payee_search\":\"café\"}"), &buf));
    try std.testing.expectEqualSlices(i64, &.{ 101, 105 }, transactionIds(try t.rows("query_transactions", "{\"payee_search\":\"CAFé\"}"), &buf));
    // SQLite's lower() folds ASCII only, so "É" does not match "é".
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("query_transactions", "{\"payee_search\":\"CAFÉ\"}")).len);
}

test "search text is literal, not a LIKE pattern" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("query_transactions", "{\"payee_search\":\"%\"}")).len);
    try std.testing.expectEqual(@as(usize, 0), (try t.rows("query_transactions", "{\"text\":\"_\"}")).len);
}

test "limit is applied and validated" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    try std.testing.expectEqual(@as(usize, 2), (try t.rows("query_transactions", "{\"limit\":\"2\"}")).len);
    const result, const message = try t.invoke("query_transactions", "{\"limit\":0}");
    try std.testing.expectEqual(tools.Result.failed, result);
    try std.testing.expectEqualStrings("Error: 'limit' must be between 1 and 1000, got 0", message);
}
```

and `src/tools/spending_by_category.zig` with:

```zig
test "groups January spending by parent category" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const rows = try t.rows("spending_by_category", "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\"}");
    // Leaves out the salary (income), the transfer, the report-excluded
    // Cafe Luna visit and February's groceries.
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try tools.expectField(rows[0], "category", "Food & Dining");
    try tools.expectField(rows[0], "total_amount", -145.5);
    try tools.expectField(rows[0], "transaction_count", 2);
    try tools.expectField(rows[1], "category", "(Uncategorized)");
    try tools.expectField(rows[1], "total_amount", -12.25);
}

test "groups by subcategory and filters accounts" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const by_category = try t.rows("spending_by_category", "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\",\"group_by\":\"category\"}");
    try std.testing.expectEqual(@as(usize, 3), by_category.len);
    try tools.expectField(by_category[0], "category", "Groceries");
    try tools.expectField(by_category[0], "total_amount", -80.0);
    try tools.expectField(by_category[1], "category", "Restaurants");
    try tools.expectField(by_category[1], "total_amount", -65.5);

    const card = try t.rows("spending_by_category", "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\",\"account_names\":[\"Rewards Card\"],\"account_types\":[\"CHECKING\"]}");
    try std.testing.expectEqual(@as(usize, 2), card.len);
    try tools.expectField(card[0], "total_amount", -45.5);

    const savings = try t.rows("spending_by_category", "{\"start_date\":\"2024-01-01\",\"end_date\":\"2024-01-31\",\"account_types\":[\"SAVINGS\"]}");
    try std.testing.expectEqual(@as(usize, 0), savings.len);
}

test "requires an ordered date range" {
    var t = try tools.TestRun.init(.unlocked);
    defer t.deinit();
    const r1, const m1 = try t.invoke("spending_by_category", "{\"start_date\":\"2024-01-01\"}");
    try std.testing.expectEqual(tools.Result.failed, r1);
    try std.testing.expectEqualStrings("Error: 'end_date' is required (YYYY-MM-DD)", m1);
    const r2, const m2 = try t.invoke("spending_by_category", "{\"start_date\":\"2024-02-01\",\"end_date\":\"2024-01-01\"}");
    try std.testing.expectEqual(tools.Result.failed, r2);
    try std.testing.expectEqualStrings("Error: 'end_date' is before 'start_date'", m2);
}
```

- [ ] **Step 3: Run them and see them fail**

Run: `zig build test --summary all`
Expected: compile errors (`use of undeclared identifier 'tool'`).

- [ ] **Step 4: Implement both** above their tests. `src/tools/query_transactions.zig`:

```zig
//! query_transactions: transactions with filters, one row per split.
//! SQL ported from dweekly/quicken-mac-mcp (MIT), with a `text` filter over
//! payee and notes (from sgoley/quicken-mcp-server's search_transactions).

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "query_transactions",
    .description = "Query Quicken transactions, newest first. Returns one row per split, so a split transaction " ++
        "appears once per category, with `note` (whole transaction) and `split_note` (that split). " ++
        "Amounts are negative for money out. Dates are inclusive and use the posted date, or the entered date when there is none. " ++
        "Text filters match anywhere in the field, ignoring case.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"start_date":{"type":"string","description":"On or after this date, YYYY-MM-DD"},
    \\"end_date":{"type":"string","description":"On or before this date, YYYY-MM-DD"},
    \\"account_types":{"type":"array","items":{"type":"string"},"description":"Only these account types, e.g. [\"CHECKING\",\"CREDITCARD\"]"},
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Only these accounts, by exact name"},
    \\"min_amount":{"type":"number","description":"Split amount at least this (e.g. -100 for outflows of 100 or less)"},
    \\"max_amount":{"type":"number","description":"Split amount at most this (e.g. -100 for outflows of 100 or more)"},
    \\"payee_search":{"type":"string","description":"Payee name contains this"},
    \\"category":{"type":"string","description":"Category or parent category name contains this"},
    \\"text":{"type":"string","description":"Payee, note or split note contains this"},
    \\"limit":{"type":"integer","minimum":1,"maximum":1000,"description":"Maximum rows (default 100)"}
    \\}}
    ,
    .handler = run,
};

const sql =
    \\WITH matched AS (
    \\  SELECT t.Z_PK AS transaction_id, s.Z_PK AS split_id,
    \\    COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) AS ts,
    \\    a.ZNAME AS account_name, a.ZTYPENAME AS account_type, p.ZNAME AS payee,
    \\    cat.ZNAME AS category, parent_cat.ZNAME AS parent_category,
    \\    s.ZAMOUNT AS amount, t.ZNOTE AS note, s.ZNOTE AS split_note
    \\  FROM ZTRANSACTION t
    \\  JOIN ZACCOUNT a ON t.ZACCOUNT = a.Z_PK
    \\  LEFT JOIN ZUSERPAYEE p ON t.ZUSERPAYEE = p.Z_PK
    \\  LEFT JOIN ZCASHFLOWTRANSACTIONENTRY s ON s.ZPARENT = t.Z_PK
    \\  LEFT JOIN ZTAG cat ON s.ZCATEGORYTAG = cat.Z_PK
    \\    AND cat.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  LEFT JOIN ZTAG parent_cat ON cat.ZPARENTCATEGORY = parent_cat.Z_PK
    \\  WHERE (?1 IS NULL OR COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) >= ?1)
    \\    AND (?2 IS NULL OR COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) < ?2)
    \\    AND (?3 IS NULL OR UPPER(a.ZTYPENAME) IN (SELECT UPPER(value) FROM json_each(?3)))
    \\    AND (?4 IS NULL OR a.ZNAME IN (SELECT value FROM json_each(?4)))
    \\    AND (?5 IS NULL OR s.ZAMOUNT >= ?5)
    \\    AND (?6 IS NULL OR s.ZAMOUNT <= ?6)
    \\    AND (?7 IS NULL OR instr(lower(p.ZNAME), lower(?7)) > 0)
    \\    AND (?8 IS NULL OR instr(lower(cat.ZNAME), lower(?8)) > 0
    \\                    OR instr(lower(parent_cat.ZNAME), lower(?8)) > 0)
    \\    AND (?9 IS NULL OR instr(lower(p.ZNAME), lower(?9)) > 0
    \\                    OR instr(lower(t.ZNOTE), lower(?9)) > 0
    \\                    OR instr(lower(s.ZNOTE), lower(?9)) > 0)
    \\  ORDER BY ts DESC, transaction_id DESC, split_id
    \\  LIMIT ?10
    \\)
    \\SELECT json_group_array(json_object(
    \\  'transaction_id', transaction_id,
    \\  'posted_date', date(ts + 978307200, 'unixepoch'),
    \\  'account_name', account_name,
    \\  'account_type', account_type,
    \\  'payee', payee,
    \\  'category', category,
    \\  'parent_category', parent_category,
    \\  'amount', ROUND(amount, 2),
    \\  'note', note,
    \\  'split_note', split_note
    \\) ORDER BY ts DESC, transaction_id DESC, split_id)
    \\FROM matched
;

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const start = try args.date("start_date");
    const end = try args.date("end_date");
    const limit = try args.int("limit", 100);
    if (limit < 1 or limit > 1000) return args.fail("'limit' must be between 1 and 1000, got {d}", .{limit});

    return tools.queryJson(conn, arena, sql, &.{
        if (start) |d| .{ .int = d.startOfDay() } else .null,
        if (end) |d| .{ .int = d.endOfDayExclusive() } else .null,
        text(try args.jsonList("account_types")),
        text(try args.jsonList("account_names")),
        if (try args.number("min_amount")) |v| .{ .float = v } else .null,
        if (try args.number("max_amount")) |v| .{ .float = v } else .null,
        text(try args.string("payee_search")),
        text(try args.string("category")),
        text(try args.string("text")),
        .{ .int = limit },
    });
}

fn text(v: ?[]const u8) @import("../sqlite.zig").Param {
    return if (v) |s| .{ .text = s } else .null;
}
```

`src/tools/spending_by_category.zig`:

```zig
//! spending_by_category: outflows per category over a date range.
//! SQL ported from dweekly/quicken-mac-mcp (MIT): only negative splits,
//! without transfers and report-excluded transactions, keeping uncategorized
//! spending as "(Uncategorized)".

const std = @import("std");
const tools = @import("../tools.zig");

pub const tool: tools.Tool = .{
    .name = "spending_by_category",
    .description = "Total spending per category between two dates (inclusive), largest first. Counts only money out " ++
        "(negative splits), and leaves out transfers and transactions excluded from reports. Defaults to checking and " ++
        "credit card accounts and to grouping by parent category.",
    .input_schema =
    \\{"type":"object","properties":{
    \\"start_date":{"type":"string","description":"First day, YYYY-MM-DD"},
    \\"end_date":{"type":"string","description":"Last day, YYYY-MM-DD"},
    \\"account_types":{"type":"array","items":{"type":"string"},"description":"Account types to include (default [\"CHECKING\",\"CREDITCARD\"])"},
    \\"account_names":{"type":"array","items":{"type":"string"},"description":"Accounts to include by exact name; overrides account_types"},
    \\"group_by":{"type":"string","enum":["parent_category","category"],"description":"Group by parent category (default) or by subcategory"}
    \\},"required":["start_date","end_date"]}
    ,
    .handler = run,
};

const sql =
    \\WITH spend AS (
    \\  SELECT CASE WHEN ?4 = 'category' THEN COALESCE(cat.ZNAME, '(Uncategorized)')
    \\              ELSE COALESCE(parent_cat.ZNAME, cat.ZNAME, '(Uncategorized)') END AS category,
    \\         s.ZAMOUNT AS amount, t.Z_PK AS transaction_id
    \\  FROM ZTRANSACTION t
    \\  JOIN ZACCOUNT a ON t.ZACCOUNT = a.Z_PK
    \\  JOIN ZCASHFLOWTRANSACTIONENTRY s ON s.ZPARENT = t.Z_PK
    \\  LEFT JOIN ZTAG cat ON s.ZCATEGORYTAG = cat.Z_PK
    \\    AND cat.Z_ENT = (SELECT Z_ENT FROM Z_PRIMARYKEY WHERE Z_NAME = 'CategoryTag')
    \\  LEFT JOIN ZTAG parent_cat ON cat.ZPARENTCATEGORY = parent_cat.Z_PK
    \\  WHERE COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) >= ?1
    \\    AND COALESCE(t.ZPOSTEDDATE, t.ZENTEREDDATE) < ?2
    \\    AND CASE WHEN ?5 IS NOT NULL THEN a.ZNAME IN (SELECT value FROM json_each(?5))
    \\             ELSE UPPER(a.ZTYPENAME) IN (SELECT UPPER(value) FROM json_each(?3)) END
    \\    AND s.ZAMOUNT < 0
    \\    AND t.ZTARGETACCOUNT IS NULL
    \\    AND t.ZSENDACCOUNT IS NULL
    \\    AND NULLIF(TRIM(s.ZTRANSFER), '') IS NULL
    \\    AND COALESCE(t.ZEXCLUDEFROMREPORTS, 0) = 0
    \\), totals AS (
    \\  SELECT category, ROUND(SUM(amount), 2) AS total_amount,
    \\         COUNT(DISTINCT transaction_id) AS transaction_count
    \\  FROM spend GROUP BY category
    \\)
    \\SELECT json_group_array(json_object(
    \\  'category', category,
    \\  'total_amount', total_amount,
    \\  'transaction_count', transaction_count
    \\) ORDER BY total_amount, category)
    \\FROM totals
;

const GroupBy = enum { parent_category, category };

fn run(conn: *tools.Connection, arena: std.mem.Allocator, args: *tools.Args) ![]const u8 {
    const start = try args.requiredDate("start_date");
    const end = try args.requiredDate("end_date");
    if (end.startOfDay() < start.startOfDay()) return args.fail("'end_date' is before 'start_date'", .{});
    const group_by = try args.choice(GroupBy, "group_by") orelse .parent_category;
    const account_types = try args.jsonList("account_types") orelse "[\"CHECKING\",\"CREDITCARD\"]";
    const account_names = try args.jsonList("account_names");

    return tools.queryJson(conn, arena, sql, &.{
        .{ .int = start.startOfDay() },
        .{ .int = end.endOfDayExclusive() },
        .{ .text = account_types },
        .{ .text = @tagName(group_by) },
        if (account_names) |n| .{ .text = n } else .null,
    });
}
```

- [ ] **Step 5: Run the tests and see them pass**

Run: `zig build test --summary all`
Expected: `test success`. The January spending test is the key check: Food & Dining −145.50 over 2 transactions, (Uncategorized) −12.25, and nothing from the salary, the transfer, the report-excluded visit or February.

- [ ] **Commit (the user runs git).** Stop and ask the user to commit. Suggested:

```bash
git add src/tools.zig src/tools/query_transactions.zig src/tools/spending_by_category.zig
git commit -m "feat(tools): add query_transactions and spending_by_category"
```

---

### Task 6: Audit log

**Files:**
- Create: `src/audit.zig`
- Modify: `src/root.zig`: add `pub const audit = @import("audit.zig");`

**Interfaces:**
- Produces: `audit.path(arena, env: *const std.process.Environ.Map, diag: *std.Io.Writer) ConfigError!?[:0]const u8`, `audit.makePath(gpa, dir) !void`, `audit.entry(arena, unix_secs, ms, tool, args: ?json.Value, outcome: Outcome) ![]const u8`, `audit.Outcome = union(enum) { ok, invalid_params, tool_error }` (all `[]const u8`), `audit.Log{ .path }` with `.append(line)`, and the constants `enable_var = "TP_QUICKEN_MCP_AUDIT"` and `file_var = "TP_QUICKEN_MCP_AUDIT_FILE"`.

This is tp-things3-mcp's `src/audit.zig` with the names changed. All tools here read, so there is no list of changing tools. `loggedResult` uses tp-imap-mcp's read format, `{"bytes", "items"}`.

- [ ] **Step 1: Write the failing tests** in `src/audit.zig`. Create the file with the tests first. The implementation goes above them in step 3.

```zig
// ---------------------------------------------------------------------------

const testing = std.testing;

fn parseArgs(arena: Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{});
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
```

- [ ] **Step 2: Run them and see them fail**

Run: `zig test src/root.zig -lc /opt/homebrew/opt/sqlite/lib/libsqlite3.a --test-filter "entry:"`
Expected: a compile error (`use of undeclared identifier 'entry'`).

- [ ] **Step 3: Implement.** Put this above the tests in `src/audit.zig`:

```zig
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

/// The result as logged: its size and, for a JSON array, its length (as
/// tp-imap-mcp logs reads).
fn loggedResult(arena: Allocator, result: []const u8) Allocator.Error!Value {
    var o: ObjectMap = .empty;
    try o.put(arena, "bytes", .{ .integer = @intCast(result.len) });
    const parsed: ?Value = std.json.parseFromSliceLeaky(Value, arena, result, .{}) catch null;
    if (parsed) |p| if (p == .array) try o.put(arena, "items", .{ .integer = @intCast(p.array.items.len) });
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
```

- [ ] **Step 4: Run the tests and see them pass**

Run: `zig build test --summary all`
Expected: `test success`, with every test passing and no leaks reported.

- [ ] **Commit (the user runs git).** Stop and ask the user to commit. Suggested:

```bash
git add src/audit.zig src/root.zig
git commit -m "feat(audit): log every tool call to an owner-only JSON Lines file"
```

---

### Task 7: MCP over stdio and the entry point

**Files:**
- Create: `src/mcp.zig`
- Replace: `src/main.zig` (the scaffold, including its fuzz example), `src/root.zig` (final form)

**Interfaces:**
- Consumes: `tools.call`, `tools.all`, `tools.Connection`, `tools.TestRun`, `audit.*`.
- Produces: `mcp.Context{ conn: *tools.Connection, audit: ?*audit.Log = null }`, `mcp.handleMessage(ctx, arena, line, out) !void` (writes zero or one response line), `mcp.server_name`, `mcp.server_version`.

- [ ] **Step 1: Write the final `src/root.zig`:**

```zig
//! tp-quicken-mcp: a read-only MCP server for Quicken for Mac (ADR 0001).

const std = @import("std");

pub const sqlite = @import("sqlite.zig");
pub const dates = @import("dates.zig");
pub const quicken_db = @import("quicken_db.zig");
pub const tools = @import("tools.zig");
pub const mcp = @import("mcp.zig");
pub const audit = @import("audit.zig");

test {
    std.testing.refAllDecls(@This());
    _ = @import("fixture.zig");
}
```

- [ ] **Step 2: Write the failing tests** in `src/mcp.zig`. Create the file with the tests first. The implementation goes above them in step 4.

```zig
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
        "\"inputSchema\":{\"type\":\"object\"",
        "\"readOnlyHint\":true",
    });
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
```

- [ ] **Step 3: Run them and see them fail**

Run: `zig test src/root.zig -lc /opt/homebrew/opt/sqlite/lib/libsqlite3.a --test-filter "ping answers"`
Expected: a compile error (`use of undeclared identifier 'handleMessage'`).

- [ ] **Step 4: Implement.** Put this above the tests in `src/mcp.zig`:

```zig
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
pub const server_version = "0.1.0";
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
        // A response to a request we never sent; nothing to do.
        else => return,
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
```

- [ ] **Step 5: Run the tests and see them pass**

Run: `zig build test --summary all`
Expected: `test success`, with every test passing and no leaks reported.

- [ ] **Step 6: Replace `src/main.zig`.** Write the test first:

```zig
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
```

then the program above it:

```zig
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
    \\
    \\Serves MCP over stdio. The Quicken file is --db, or else QUICKEN_DB_PATH:
    \\a .quicken bundle or the data file inside it.
    \\
;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    const args = try init.minimal.args.toSlice(init.arena.allocator());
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
```

- [ ] **Step 7: Run everything**

Run: `zig build test --summary all && zig fmt --check src build.zig`
Expected: `test success` (46 tests: 45 library, 1 executable) and no fmt output.

- [ ] **Step 8: Smoke-test the binary on the user's real file** (read-only). With Quicken closed, a locked-data error is the correct answer:

```bash
zig build -Doptimize=safe
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_accounts","arguments":{}}}' \
  '{"jsonrpc":"2.0","id":4,"method":"ping"}' \
| TP_QUICKEN_MCP_AUDIT=0 QUICKEN_DB_PATH="$HOME/sort/2.Areas/finance/<your file>.quicken" ./zig-out/bin/tp_quicken_mcp
otool -L zig-out/bin/tp_quicken_mcp
```

Expected: 4 response lines. `initialize` echoes `2025-06-18`. `tools/list` names 4 tools, each with `"readOnlyHint":true`. Call 3 is `isError: true` with "the Quicken data is locked" (or real rows if Quicken is open). `ping` is `"result":{}`. `otool` lists only libSystem.

- [ ] **Step 9: Smoke-test an oversized request** (Review Focus 5):

```bash
python3 -c "import json;print(json.dumps({'jsonrpc':'2.0','id':9,'method':'tools/call','params':{'name':'query_transactions','arguments':{'text':'x'*200000}}}));print(json.dumps({'jsonrpc':'2.0','id':10,'method':'ping'}))" \
| TP_QUICKEN_MCP_AUDIT=0 ./zig-out/bin/tp_quicken_mcp 2>/dev/null | cut -c1-120
```

Expected: two lines. `id` 9 is a tool error ("no Quicken file is configured"), and `id` 10 is `{}`.

- [ ] **Commit (the user runs git).** Stop and ask the user to commit. Suggested:

```bash
git add src/mcp.zig src/main.zig src/root.zig
git commit -m "feat(mcp): serve the tools over stdio with protocol negotiation and auditing"
```

---

### Task 8: Install targets and documentation

**Files:**
- Create: `tools/mcp_config.zig` (copy), `config/mcp.example.json`, `README.md`
- Modify: `build.zig`, `.gitignore`, `CLAUDE.md`

**Interfaces:**
- Consumes: the `exe` artifact and the `test` step in `build.zig`.
- Produces: the `install-local`, `uninstall-local`, `install-claude-code`, `uninstall-claude-code`, `install-claude-desktop`, `uninstall-claude-desktop`, `install-chatgpt` and `uninstall-chatgpt` build steps.

- [ ] **Step 1: Copy the helper and change its placeholder**

```bash
mkdir -p tools config
cp ../tp-things3-mcp/tools/mcp_config.zig tools/mcp_config.zig
sed -i '' 's/const placeholder = "@THINGS3_MCP@";/const placeholder = "@TP_QUICKEN_MCP@";/' tools/mcp_config.zig
grep -n 'const placeholder' tools/mcp_config.zig   # → "@TP_QUICKEN_MCP@"
```

Nothing else changes. Its tests are self-contained and still pass.

- [ ] **Step 2: Create `config/mcp.example.json`:**

```json
{
  "mcpServers": {
    "quicken": {
      "command": "@TP_QUICKEN_MCP@",
      "env": {
        "QUICKEN_DB_PATH": "/Users/you/Documents/Your Finances.quicken"
      }
    }
  }
}
```

then add `config/mcp.json` to `.gitignore`, because it will hold the user's real path. Ask the user for that path and create their `config/mcp.json` from the example; don't guess it.

- [ ] **Step 3: Add the steps to `build.zig`.** Insert this before the `clean` step:

```zig
    // install-local and the per-client install steps, ported from
    // tp-things3-mcp. `install` is taken by the default step (which honours
    // --prefix), so the fixed-destination copy gets its own name.
    const home = b.graph.environ_map.get("HOME") orelse @panic("HOME is not set");
    const bin_dir = b.pathJoin(&.{ home, ".local", "bin" });

    const make_bin_dir = b.addSystemCommand(&.{ "mkdir", "-p", bin_dir });
    make_bin_dir.has_side_effects = true;

    const copy_exe = b.addSystemCommand(&.{ "install", "-m", "755" });
    copy_exe.addFileArg(exe.getEmittedBin());
    copy_exe.addArg(b.pathJoin(&.{ bin_dir, exe.name }));
    copy_exe.has_side_effects = true;
    copy_exe.step.dependOn(&make_bin_dir.step);
    b.step("install-local", "Install the server into $HOME/.local/bin").dependOn(&copy_exe.step);

    const remove_exe = b.addSystemCommand(&.{ "rm", "-f", b.pathJoin(&.{ bin_dir, exe.name }) });
    remove_exe.has_side_effects = true;
    b.step("uninstall-local", "Remove the server from $HOME/.local/bin").dependOn(&remove_exe.step);

    addClientSteps(b, home, b.pathJoin(&.{ bin_dir, exe.name }), &copy_exe.step, test_step);
```

and append this function at the end of the file:

```zig
/// install-<client> / uninstall-<client> steps that register the server from
/// config/mcp.json with each MCP client. Installing first runs install-local,
/// so the client always points at $HOME/.local/bin/tp_quicken_mcp.
/// config/mcp.json holds the user's QUICKEN_DB_PATH and is not committed;
/// copy it from config/mcp.example.json.
fn addClientSteps(b: *std.Build, home: []const u8, installed_bin: []const u8, install_local: *std.Build.Step, test_step: *std.Build.Step) void {
    const helper = b.addExecutable(.{
        .name = "mcp_config",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/mcp_config.zig"),
            .target = b.graph.host,
        }),
    });
    const template = b.path("config/mcp.json");

    const helper_tests = b.addTest(.{ .root_module = helper.root_module });
    test_step.dependOn(&b.addRunArtifact(helper_tests).step);

    // Claude Desktop: mcpServers in its JSON config.
    const desktop_config = b.pathJoin(&.{ home, "Library", "Application Support", "Claude", "claude_desktop_config.json" });
    const desktop = b.addRunArtifact(helper);
    desktop.addArg("install-json");
    desktop.addFileArg(template);
    desktop.addArgs(&.{ installed_bin, desktop_config });
    desktop.has_side_effects = true;
    desktop.step.dependOn(install_local);
    b.step("install-claude-desktop", "Install the server and add it to Claude Desktop (restart Claude afterwards)").dependOn(&desktop.step);

    const desktop_off = b.addRunArtifact(helper);
    desktop_off.addArg("uninstall-json");
    desktop_off.addFileArg(template);
    desktop_off.addArg(desktop_config);
    desktop_off.has_side_effects = true;
    b.step("uninstall-claude-desktop", "Remove the server from Claude Desktop's config").dependOn(&desktop_off.step);

    // Claude Code: through its own CLI, at user scope. add-json refuses to
    // overwrite, so any previous registration is removed first.
    const code = b.addSystemCommand(&.{
        "/bin/sh", "-c",
        \\set -e
        \\command -v claude >/dev/null || { echo "claude (Claude Code) is not on PATH" >&2; exit 1; }
        \\name=$("$0" name "$1")
        \\claude mcp remove --scope user "$name" >/dev/null 2>&1 || true
        \\claude mcp add-json --scope user "$name" "$("$0" entry "$1" "$2")"
    });
    code.addArtifactArg(helper);
    code.addFileArg(template);
    code.addArg(installed_bin);
    code.has_side_effects = true;
    code.step.dependOn(install_local);
    b.step("install-claude-code", "Install the server and register it with Claude Code (user scope)").dependOn(&code.step);

    const code_off = b.addSystemCommand(&.{
        "/bin/sh", "-c",
        \\set -e
        \\command -v claude >/dev/null || { echo "claude (Claude Code) is not on PATH" >&2; exit 1; }
        \\claude mcp remove --scope user "$("$0" name "$1")"
    });
    code_off.addArtifactArg(helper);
    code_off.addFileArg(template);
    code_off.has_side_effects = true;
    b.step("uninstall-claude-code", "Unregister the server from Claude Code (user scope)").dependOn(&code_off.step);

    // ChatGPT desktop app (and Codex CLI): [mcp_servers.*] in config.toml.
    const codex_home = b.graph.environ_map.get("CODEX_HOME") orelse b.pathJoin(&.{ home, ".codex" });
    const codex_config = b.pathJoin(&.{ codex_home, "config.toml" });
    const chatgpt = b.addRunArtifact(helper);
    chatgpt.addArg("install-toml");
    chatgpt.addFileArg(template);
    chatgpt.addArgs(&.{ installed_bin, codex_config });
    chatgpt.has_side_effects = true;
    chatgpt.step.dependOn(install_local);
    b.step("install-chatgpt", "Install the server and add it to ChatGPT/Codex (~/.codex/config.toml)").dependOn(&chatgpt.step);

    const chatgpt_off = b.addRunArtifact(helper);
    chatgpt_off.addArg("uninstall-toml");
    chatgpt_off.addFileArg(template);
    chatgpt_off.addArg(codex_config);
    chatgpt_off.has_side_effects = true;
    b.step("uninstall-chatgpt", "Remove the server from ChatGPT/Codex's config.toml").dependOn(&chatgpt_off.step);
}
```

- [ ] **Step 4: Check the steps and the helper**

Run: `zig build test --summary all && zig build --help | grep -E 'install-|uninstall-' && zig run tools/mcp_config.zig -- entry config/mcp.json /Users/you/.local/bin/tp_quicken_mcp`
Expected: `test success`, now including the helper's 5 tests. Eight install/uninstall steps are listed, and the entry prints as `{"command":"/Users/you/.local/bin/tp_quicken_mcp","env":{"QUICKEN_DB_PATH":…}}`.

- [ ] **Step 5: Write `README.md`.** It must cover these, as the siblings' READMEs do:
  - What the server does and that it is read-only.
  - Requirements: macOS, Zig 0.17.1, `brew install sqlite`, and Quicken running with the file open (why: the data file is an encrypted stub otherwise).
  - Build, test, and `install-claude-code` (copy `config/mcp.example.json` to `config/mcp.json` and set `QUICKEN_DB_PATH` first).
  - Configuration: `QUICKEN_DB_PATH` / `--db` (bundle or `data` file), `TP_QUICKEN_MCP_AUDIT`, `TP_QUICKEN_MCP_AUDIT_FILE`, `XDG_STATE_HOME`.
  - One section per tool: its arguments (from its `input_schema`), output fields, and semantics (inclusive dates, UTC day boundaries, rows per split, what spending excludes, ASCII-only case folding).
  - Verifying by hand with the `printf | tp_quicken_mcp` recipe from Task 7.
  - Credits: dweekly/quicken-mac-mcp (MIT) for schema knowledge and SQL; sgoley/quicken-mcp-server for the balance and text-search ideas.

- [ ] **Step 6: Update `CLAUDE.md`.** Replace "Project state" with a short description of what exists now. Replace the single-test command with
  `zig test src/root.zig -lc /opt/homebrew/opt/sqlite/lib/libsqlite3.a --test-filter "<name>"`. Drop the fuzz command, since the scaffold fuzz test is gone. List the new build steps. Add the architecture flow (`main` → `mcp.handleMessage` → `tools.call` → `quicken_db.Connection.get` → one SQL query) and the rule that the Quicken database is never opened writable.

- [ ] **Step 7: Final check**

Run: `zig build test --summary all && zig fmt --check src tools build.zig && zig build -Doptimize=safe`
Expected: all green.

- [ ] **Commit (the user runs git).** Stop and ask the user to commit. Suggested:

```bash
git add build.zig .gitignore tools/mcp_config.zig config/mcp.example.json README.md CLAUDE.md
git commit -m "feat(build): add install targets for MCP clients and document the server"
```

---

## Live verification (needs the user, with Quicken open)

1. `zig build install-claude-code -Doptimize=safe` (after `config/mcp.json` exists), then restart Claude Code.
2. Ask: "list my Quicken accounts", "what did I spend by category last month?", "find transactions mentioning <a payee>".
3. Compare a few numbers with Quicken's own register and reports. **Check the posted dates of a few transactions against the register.** Day boundaries are taken in UTC, as in the reference server. If Quicken stores local midnight in a timezone east of UTC, dates would show one day early. That would be a fix in `dates.zig` and in the SQL `date(...)` calls.
4. `tail ~/.local/state/tp-quicken-mcp/audit.log`: one line per call, no amounts or payees in `result`.

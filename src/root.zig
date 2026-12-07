//! tp-quicken-mcp: a read-only MCP server for Quicken for Mac (ADR 0001).

const std = @import("std");
const Io = std.Io;

pub const sqlite = @import("sqlite.zig");
pub const dates = @import("dates.zig");
pub const quicken_db = @import("quicken_db.zig");
pub const tools = @import("tools.zig");
pub const audit = @import("audit.zig");

/// Scaffold placeholder still used by the scaffold main.zig; removed in Task 7.
pub fn printAnotherMessage(writer: *Io.Writer) Io.Writer.Error!void {
    try writer.print("Run `zig build test` to run the tests.\n", .{});
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("fixture.zig");
}

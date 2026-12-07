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

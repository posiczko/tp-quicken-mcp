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

    /// Core Data timestamp of the next month's first midnight: the exclusive
    /// upper bound for "in or before this month".
    pub fn endOfMonthExclusive(d: Date) i64 {
        const next: Date = if (d.month == 12)
            .{ .year = d.year + 1, .month = 1, .day = 1 }
        else
            .{ .year = d.year, .month = d.month + 1, .day = 1 };
        return next.startOfDay();
    }

    /// The month as Quicken's budgets number it: 202401 for January 2024.
    pub fn monthNumber(d: Date) i64 {
        return @as(i64, d.year) * 100 + d.month;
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

test "month bounds and numbers" {
    try std.testing.expectEqual(Date.parse("2024-03-01").?.startOfDay(), Date.parse("2024-02-01").?.endOfMonthExclusive());
    try std.testing.expectEqual(Date.parse("2024-01-01").?.startOfDay(), Date.parse("2023-12-01").?.endOfMonthExclusive());
    try std.testing.expectEqual(@as(i64, 202401), Date.parse("2024-01-01").?.monthNumber());
}

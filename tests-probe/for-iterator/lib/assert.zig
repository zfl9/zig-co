const std = @import("std");

/// Panic-based assertion for the side suites. `std.debug.assert` lowers to
/// `unreachable`, which ReleaseFast treats as an assumption and removes, so a
/// three-mode run would stop checking values in that mode. A panic keeps the
/// assertion and its source location in every mode.
pub fn assert(ok: bool, comptime src: std.builtin.SourceLocation) void {
    if (!ok) std.debug.panic("for-iterator assertion failed at {s}:{d}", .{ src.file, src.line });
}

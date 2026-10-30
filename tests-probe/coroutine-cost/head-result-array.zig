// [coroutine cost: head size] Head size for Result=[64]u8.
// Run: ./work/tools/suites/run-coroutine-cost-probes.sh head-result-array
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §3.1.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = [64]u8;
    pub const ResumeArg = struct {};
    pub const extra: u64 = 7;
};
pub fn main() void {
    const T = @Task();
    std.debug.print("result=[64]u8 size={d} align={d} state={d}\n", .{ @sizeOf(T), @alignOf(T), @sizeOf(@TypeOf(@as(T, undefined).state)) });
}

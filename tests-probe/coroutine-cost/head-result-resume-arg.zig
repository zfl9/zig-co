// [coroutine cost: head size] Head size for Result=u32, ResumeArg=8 B.
// Run: ./work/tools/suites/run-coroutine-cost-probes.sh head-result-resume-arg
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §3.1.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct { fd: i32, ev: u32 };
    pub const extra: u64 = 7;
};
pub fn main() void {
    const T = @Task();
    std.debug.print("result=u32 size={d} align={d} state={d}\n", .{ @sizeOf(T), @alignOf(T), @sizeOf(@TypeOf(@as(T, undefined).state)) });
}

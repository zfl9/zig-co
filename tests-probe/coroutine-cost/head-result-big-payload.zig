// [coroutine cost: head size] Head size for Result=64 B struct, ResumeArg=64 B struct.
// Run: ./work/tools/suites/run-coroutine-cost-probes.sh head-result-big-payload
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §3.1.
const std = @import("std");
const Big = struct { a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64 };
pub const ZTaskContext = struct {
    pub const Result = Big; // 64-byte result
    pub const ResumeArg = Big; // 64-byte resume payload
};
pub fn main() void {
    std.debug.print("head={d} align={d} state={d}\n", .{ @sizeOf(@Task()), @alignOf(@Task()), @sizeOf(@TypeOf(@as(@Task(), undefined).state)) });
}

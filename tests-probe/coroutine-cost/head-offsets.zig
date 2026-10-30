// [coroutine cost: head layout] Field offsets of @Task() for the dominant Result=u32,
// ResumeArg=struct{} configuration. Run: ./work/tools/suites/run-coroutine-cost-probes.sh head-offsets
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §3.1.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
pub fn main() void {
    const T = @Task();
    std.debug.print("size={d} align={d}\n", .{ @sizeOf(T), @alignOf(T) });
    inline for (@typeInfo(T).@"struct".fields) |f| {
        std.debug.print("  {s}: offset={d} size={d} align={d}\n", .{ f.name, @offsetOf(T, f.name), @sizeOf(f.type), @alignOf(f.type) });
    }
}

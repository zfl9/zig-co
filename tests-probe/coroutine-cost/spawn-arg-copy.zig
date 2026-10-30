// [coroutine cost: spawn args] A 1 KB @spawn argument lands in the frame params slots without
// an intermediate copy in optimized IR. Run: ./work/tools/suites/run-coroutine-cost-probes.sh spawn-arg-copy
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §3.3, §5.7.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const Big = struct { data: [1024]u8 };
zfn worker(b: Big, n: u32) u32 {
    _ = @yield();
    return @as(u32, b.data[0]) + n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();
    var big: Big = undefined;
    big.data[0] = 9;
    const t = try @spawn(alloc, worker, .{ big, 3 });
    std.debug.print("after spawn: {}\n", .{t.state});
    while (t.state == .yielded) @resume(t, .{});
    std.debug.print("r={d} size={d}\n", .{ t.state.done, t.alloc_size });
    t.free(alloc);
}

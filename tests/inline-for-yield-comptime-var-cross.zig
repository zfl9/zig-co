const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// inline for with a @yield carrying a comptime var inside the unrolled body
// A comptime var v increments inside inline for (0..3) and then @yield; verifies the multi-segment
// reload and the comptime var frame slot after unrolling.
zfn worker() u32 {
    var sum: u32 = 0;
    inline for (0..3) |i| {
        comptime var v: u32 = i;
        v += 1;
        sum += v;
        @yield();
        sum += v;
    }
    return sum;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), worker, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    // i=0: v=1 sum=1 yield 1->2; i=1: v=2 sum=4 yield 6; i=2: v=3 sum=9 yield 12
    if (task.state.done != 12) {
        std.debug.print("FAIL inline-for-yield-comptime-var-cross: {d}\n", .{task.state.done});
        return error.InlineForComptimeVarFail;
    }
    std.debug.print("ok inline-for-yield-comptime-var-cross: {d}\n", .{task.state.done});
}

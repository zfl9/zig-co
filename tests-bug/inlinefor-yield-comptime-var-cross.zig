const std = @import("std");
// inline for with a @yield carrying a comptime var inside the unrolled body
// A comptime var v increments inside inline for (0..3) and then @yield; verifies the multi-segment
// reload and the comptime var frame slot after unrolling.
z_fn worker() u32 {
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
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    // i=0: v=1 sum=1 yield 1->2; i=1: v=2 sum=4 yield 6; i=2: v=3 sum=9 yield 12
    if (rt.result != 12) @panic("inlinefor comptime var fail");
}

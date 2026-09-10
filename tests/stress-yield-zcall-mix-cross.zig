const std = @import("std");
// Stress: @yield x5 alternating with z_call x5 (a deep frame chain plus multiple children slots).
// s is passed as the argument to leaf(s)=s+1 -> exponential growth 0->1->3->7->15->31.
// (2026-09-03 correction: an earlier assertion had want 5 by mistake -- assuming leaf always adds 1;
// in fact s is passed to leaf as an argument and leaf(s)=s+1, so s doubles and adds one each time.
// The behavior was always correct.)
z_fn leaf(x: u32) u32 { return x + 1; }
z_fn worker() u32 {
    var s: u32 = 0;
    s += z_call leaf(s);
    @yield();
    s += z_call leaf(s);
    @yield();
    s += z_call leaf(s);
    @yield();
    s += z_call leaf(s);
    @yield();
    s += z_call leaf(s);
    @yield();
    return s;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    if (rt.result != 31) @panic("stress mix fail");
    std.debug.print("ok stress-yield-zcall-mix: 31\n", .{});
}

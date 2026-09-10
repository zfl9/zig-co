const std = @import("std");
// Pin the mix12d family regression (root-cause fix for the loop-head refresh): two tasks alternating, with
// z_call + @yield + debug.print inside a z_fn in the loop (printing changes the stack shape -- the pinned
// "loop-head reserved slot polluted by lockStderrWriter" scenario). Expect ra=rb=465.
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        const r = z_call leaf(i + 1);
        @yield();
        acc += r;
        std.debug.print("w i={d} acc={d}\n", .{ i, acc });
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const n: u32 = 30;
    const ra = try @spawn(alloc, worker, .{n});
    const rb = try @spawn(alloc, worker, .{n});
    var sa: u8 = 0;
    var sb: u8 = 0;
    var round: usize = 0;
    while (sa != 1 or sb != 1) {
        if (sa != 1) sa = @resume(ra);
        if (sb != 1) sb = @resume(rb);
        round += 1;
        if (round > 200) @panic("too many rounds");
    }
    if (ra.result != 465 or rb.result != 465) @panic("value mismatch");
    std.debug.print("ra={d} rb={d}\n", .{ ra.result, rb.result });
}
const std = @import("std");
// Stress: a combined scenario -- 3 tasks alternating, each looping 30 rounds internally over
// { z_call + @yield + acc frame-slot update }, close to a real event loop.
// Expect: a=sum(1..30)*1, b=*2, c=*3 (verified in main with an ordinary loop using the same formula).
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker_a(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        const r = z_call leaf(i + 1);
        @yield();
        acc += r;
    }
    return acc;
}
z_fn worker_b(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        const r = z_call leaf(i + 1);
        @yield();
        @yield();
        acc += r * 2;
    }
    return acc;
}
z_fn worker_c(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        @yield();
        const r = z_call leaf(i + 1);
        acc += r * 3;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const n: u32 = 30;
    const ra = try @spawn(alloc, worker_a, .{n});
    const rb = try @spawn(alloc, worker_b, .{n});
    const rc = try @spawn(alloc, worker_c, .{n});
    var sa: u8 = 0;
    var sb: u8 = 0;
    var sc: u8 = 0;
    var round: usize = 0;
    while (sa != 1 or sb != 1 or sc != 1) {
        if (sa != 1) sa = @resume(ra);
        if (sb != 1) sb = @resume(rb);
        if (sc != 1) sc = @resume(rc);
        round += 1;
        if (round > 500) @panic("too many rounds");
    }
    var ea: u32 = 0;
    var eb: u32 = 0;
    var ec: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        ea += i + 1;
        eb += (i + 1) * 2;
        ec += (i + 1) * 3;
    }
    if (ra.result != ea) @panic("ra mismatch");
    if (rb.result != eb) @panic("rb mismatch");
    if (rc.result != ec) @panic("rc mismatch");
    std.debug.print("t:ok\n", .{});
}

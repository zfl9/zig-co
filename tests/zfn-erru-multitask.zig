// Combined: multiple tasks plus error unions (parallel tasks, one failing and one succeeding)
const std = @import("std");

z_fn good(n: u32) anyerror!u32 {
    @yield();
    return n * 10;
}

z_fn bad(n: u32) anyerror!u32 {
    @yield();
    if (n == 0) return error.Boom;
    return n;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt1 = try @spawn(alloc, good, .{3});
    const rt2 = try @spawn(alloc, bad, .{0});
    var sig: u8 = undefined;
    var done: u32 = 0;
    var guard: u32 = 0;
    while (done < 2) {
        guard += 1;
        if (guard > 20) @panic("loop guard");
        sig = @resume(rt1);
        if (sig == 1) done += 1;
        sig = @resume(rt2);
        if (sig == 1) done += 1;
    }
    if (rt1.result) |v| {
        if (v != 30) @panic("good: want 30");
    } else |_| {
        @panic("good: unexpected error");
    }
    if (rt2.result) |_| {
        @panic("bad: expected error");
    } else |e| {
        if (e != error.Boom) @panic("bad: wrong error");
    }
}
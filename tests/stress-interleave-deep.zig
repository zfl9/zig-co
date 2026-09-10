const std = @import("std");
// Stress: two tasks alternating very deep (the reproduction shape for the residual pitfall) --
// each task suspends 200 times inside a loop and they are resumed alternately 400 times.
// Derived spill slots and frame slots must not be polluted when switching between tasks.
// Expect: a's result = the linear recurrence acc += i*3+1 over 200 rounds, b's result = acc +=
// i*5+7 over 200 rounds.
z_fn deep_a(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 1;
    while (i < n) : (i += 1) {
        @yield();
        acc = acc + i * 3 + 1;
    }
    return acc;
}
z_fn deep_b(m: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 2;
    while (i < m) : (i += 1) {
        @yield();
        acc = acc + i * 5 + 7;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const na: u32 = 200;
    const nb: u32 = 200;
    const ra = try @spawn(alloc, deep_a, .{na});
    const rb = try @spawn(alloc, deep_b, .{nb});
    var sa: u8 = 0;
    var sb: u8 = 0;
    var round: usize = 0;
    while (sa != 1 or sb != 1) {
        if (sa != 1) sa = @resume(ra);
        if (sb != 1) sb = @resume(rb);
        round += 1;
        if (round > 2000) @panic("too many rounds");
    }
    // Expected values: computed by recurrence (verified in main with an ordinary loop, to avoid
    // hand arithmetic)
    var ea: u32 = 1;
    var eb: u32 = 2;
    var i: u32 = 0;
    while (i < na) : (i += 1) ea = ea + i * 3 + 1;
    i = 0;
    while (i < nb) : (i += 1) eb = eb + i * 5 + 7;
    if (ra.result != ea) @panic("ra mismatch");
    if (rb.result != eb) @panic("rb mismatch");
    std.debug.print("t:ok\n", .{});
}

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Stress: two tasks alternating very deep (the reproduction shape for the unlowered-z-instruction pitfall) --
// each task suspends 200 times inside a loop and they are resumed alternately 400 times.
// Derived spill slots and frame slots must not be polluted when switching between tasks.
// Expect: a's result = the linear recurrence acc += i*3+1 over 200 rounds, b's result = acc +=
// i*5+7 over 200 rounds.
zfn deep_a(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 1;
    while (i < n) : (i += 1) {
        @yield();
        acc = acc + i * 3 + 1;
    }
    return acc;
}
zfn deep_b(m: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 2;
    while (i < m) : (i += 1) {
        @yield();
        acc = acc + i * 5 + 7;
    }
    return acc;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const na: u32 = 200;
    const nb: u32 = 200;
    const t_a = try @spawn(alloc, deep_a, .{na});
    defer t_a.free(alloc);
    const t_b = try @spawn(alloc, deep_b, .{nb});
    defer t_b.free(alloc);
    var done_a = false;
    var done_b = false;
    var round: usize = 0;
    while (!done_a or !done_b) {
        if (!done_a) {
            if (t_a.state == .yielded) @resume(t_a, {});
            if (t_a.state == .done) done_a = true;
        }
        if (!done_b) {
            if (t_b.state == .yielded) @resume(t_b, {});
            if (t_b.state == .done) done_b = true;
        }
        round += 1;
        if (round > 2000) return error.TooManyRounds;
    }
    // Expected values: computed by recurrence (verified in main with an ordinary loop, to avoid
    // hand arithmetic)
    var ea: u32 = 1;
    var eb: u32 = 2;
    var i: u32 = 0;
    while (i < na) : (i += 1) ea = ea + i * 3 + 1;
    i = 0;
    while (i < nb) : (i += 1) eb = eb + i * 5 + 7;
    if (t_a.state.done != ea) return error.RaMismatch;
    if (t_b.state.done != eb) return error.RbMismatch;
    std.debug.print("t:ok\n", .{});
}

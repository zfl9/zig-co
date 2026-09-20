// Probe: a local whose only reads sit in a loop head that is re-entered after every suspension.
// The write that mutates it happens in one iteration and the read that observes it happens in the
// next, so the local is live across the `@yield` even though every one of its uses is statically
// inside the same linear segment as its allocation. Expected result: 202 + 7 = 209.
//
// The second shape exercises a conditional write: the write that sets the local lives in a nested
// body, so every later iteration skips it, and a barrier that counted it as a re-establishment would
// leave the local on the native stack. The pass log shows the allocation rule demoting the local on
// the loop-carried clause instead, which is the reading this shape documents; it is not sensitive to
// an order-only barrier, because another rule demotes that local anyway. Expected: 4 * 22 + 7 = 95.
const std = @import("std");

pub const ztask_traits = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Mode = enum { a, b };

z_fn spinner(id: u32) u32 {
    var mode: Mode = .a;
    var sum: u32 = 0;
    var round: u32 = 0;
    while (round < 4) : (round += 1) {
        switch (mode) {
            .a => sum += 1,
            .b => sum += 100,
        }
        if (round == 1) mode = .b;
        _ = @yield();
    }
    return sum + id;
}

z_fn guarded(id: u32) u32 {
    var x: u32 = 11;
    var sum: u32 = 0;
    var round: u32 = 0;
    while (round < 4) : (round += 1) {
        if (round == 0) {
            x = 22;
        }
        sum += x;
        _ = @yield();
    }
    return sum + id;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, spinner, .{7});
    while (t.state != .done) {
        if (t.state == .yielded) @resume(t, .{});
    }
    if (t.state.done != 209) return error.Want209;
    const g = try @spawn(alloc, guarded, .{7});
    while (g.state != .done) {
        if (g.state == .yielded) @resume(g, .{});
    }
    if (g.state.done != 95) return error.Want95;
}

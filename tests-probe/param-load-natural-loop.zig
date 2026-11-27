// Measurement fixture for where a stored parameter's load lands. Both parameters are read inside a
// loop that does not suspend (the @yield sits after it), and the trip count is a runtime value so the
// loop cannot be unrolled away: the loop is a natural loop, which is what makes the question
// answerable at all. The reading compiles this file to pre-optimization IR, moves the two prologue
// loads into their reader blocks, and reruns `opt -passes=default<O3>`; whether LICM hoisted them is
// recorded in `docs/discussions/2026-10-28-zfn-user-params-and-abi.md` §9. The same steps run
// against `tests/zfn-param-sparse-read.zig` for the loop that does suspend.
//
// The value check keeps the fixture a plain probe when it is not being edited.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker(n: u32, k: u32) u32 {
    var a: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        a +%= k *% i;
    }
    _ = @yield();
    return a;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer {
        if (gpa.deinit() == .leak) @panic("leak");
    }
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{ 8, 3 });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    // 3 * (0 + 1 + ... + 7) = 84
    if (t.state.done != 84) return error.ValueMismatch;
}

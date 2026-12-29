// Optimized-IR shape for stack parameter passing: the non-empty merge is a block-parameter phi
// choosing the tuple pointer on setup and null on resume, and a zcall site emits one call (one
// inline point) rather than separate setup and resume calls. One callee stays non-inlined (`noinline`) so the real call
// and its register/address arguments are visible; the other is left to LLVM inlining so the callee
// body must appear exactly once.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

noinline zfn keep_leaf(a: u32, b: u32) u32 {
    const acc: u32 = a +% b;
    @yield();
    return acc;
}

zfn inline_leaf(a: u32, b: u32) u32 {
    const acc: u32 = a *% 2 +% b;
    @yield();
    return acc;
}

zfn worker(seed: u32) u32 {
    const a = @as(u32, zcall keep_leaf(seed, 4));
    const b = @as(u32, zcall inline_leaf(seed, 6));
    return a +% b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{5});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const got = switch (task.state) {
        .done => |value| value,
        else => return error.NotDone,
    };
    // keep_leaf: 5 + 4 = 9, inline_leaf: 5 * 2 + 6 = 16 => 25
    if (got != 25) return error.ValueMismatch;
}

// The two readers of one directly placed resume value sit in the two arms of an `if`, which no
// shared reader anchor can serve: each arm runs on its own path. The segment entry can, because it
// dominates both, so `payload-load` still reports uses=2 loads=1 -- the case that separates this
// anchor from the slot half's earliest-reader rule.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker(flag: u32) u32 {
    const v: u32 = @yield();
    var acc: u32 = 0;
    if (flag == 0) {
        acc = v + 1;
    } else {
        acc = v * 2;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var flag: u32 = 0;
    while (flag <= 1) : (flag += 1) {
        const t = try @spawn(alloc, worker, .{flag});
        defer t.free(alloc);
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, 20);
        // flag = 0 -> 21, flag = 1 -> 40.
        const want: u32 = if (flag == 0) 21 else 40;
        if (t.state.done != want) return error.ValueMismatch;
    }
}

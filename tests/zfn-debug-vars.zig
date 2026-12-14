// Debug metadata corpus: a zfn whose first two parameters only feed pre-suspend values (so they
// are stack-passed and their debug location exists only on the first drive), a third parameter
// read after the yield (so it stays a frame slot and remains readable after resume), and a var and
// a const that cross the suspension. The runtime assertions are the behavioural half;
// `work/gates/check-zfn-debug-info.py` reads the pre-optimization IR for the metadata half.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(a: u32, b: u32, c: u32) u32 {
    if (@task().canceling) return 0;
    var total: u32 = a;
    const fixed: u32 = b *% 2;
    const both: u32 = a ^ b;
    @yield();
    total +%= fixed;
    return total +% c +% both;
}

fn ordinary(seed: u32) u32 {
    const doubled = seed *% 2;
    var result: u32 = doubled;
    result +%= 1;
    return result;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ 3, 4, 5 });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |value| if (value != 23) return error.ValueMismatch,
        else => return error.WantDone,
    }

    const plain = ordinary(5);
    if (plain != 11) return error.OrdinaryValueMismatch;
}

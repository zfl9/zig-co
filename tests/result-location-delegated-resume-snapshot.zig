// A callee with a direct composite result location is called through a delegated zcall from a root
// zfn, so its hidden result pointer is the root's `state.done` payload sharing bytes with
// `state.resuming`. Its resume value is snapshotted at the yield continuation before the first
// result field store writes that shared payload. Expect Pair{0x11223344, 42}.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = u32;
};

zfn leaf() Pair {
    const v = @yield();
    return .{ .a = 0x11223344, .b = v };
}

zfn worker() Pair {
    return @as(Pair, zcall leaf());
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), worker, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 42);
    if (t.state != .done) return error.NotDone;
    if (t.state.done.a != 0x11223344) return error.BadA;
    if (t.state.done.b != 42) return error.BadB;
}

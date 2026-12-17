// A call result whose single reader is a store after another caller store stays on the caller-side
// slot: a direct store delivery would write the result at the callee's return, before the
// intervening store, and the earlier write would win. The placement pin is `direct=0 stack=1`, and
// the value assertion pins the source order.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn writer(p: *u32) u32 {
    const r = zcall idx(42);
    p.* = 10;
    p.* = r;
    return 0;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var x: u32 = 0;
    const t = try @spawn(alloc, writer, .{&x});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) @panic("expected done");
    if (t.state.done != 0) @panic("writer returned wrong value");
    if (x != 42) @panic("store delivery reordered past an intervening store");
}

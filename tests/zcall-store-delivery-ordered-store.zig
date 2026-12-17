// A call result stored after an intervening caller store. The callee writes the caller-side result
// slot (`stack=1`), and both source stores execute in source order in the caller tail; the value
// assertion pins that the intervening `p.* = 10` is overwritten by the result store.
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

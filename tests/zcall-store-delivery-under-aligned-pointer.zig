// A destination pointer aligned below the result type's ABI alignment cannot use direct store
// delivery: the callee writes through a natural `*T` and promises `T`'s alignment, while the
// source store is `align(1)`. The site stays on the caller-side slot (`direct=0 stack=1`) and the
// caller's ordinary store keeps the source alignment.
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

zfn writer(p: *align(1) u32) u32 {
    p.* = zcall idx(42);
    return p.*;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var x: u32 = 0;
    const p: *align(1) u32 = @ptrCast(&x);
    const t = try @spawn(alloc, writer, .{p});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) @panic("expected done");
    if (t.state.done != 42) @panic("writer returned wrong value");
    if (x != 42) @panic("store delivery lost the destination alignment");
}

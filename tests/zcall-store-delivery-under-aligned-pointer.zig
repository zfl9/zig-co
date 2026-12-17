// A `zcall` result stored through an `align(1)` pointer. The callee writes the caller-side result
// slot (`stack=1`), and the source store runs in the caller tail with its own alignment, preserving
// the pointer's alignment promise.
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

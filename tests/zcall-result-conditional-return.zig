// A call result whose single reader is a conditional return stays on the caller-side slot: a direct
// `.result` target would make the callee write the result location at its return even when the
// branch skips the return. The placement pin is `direct=0 stack=1` for the conditional site (the
// outer store delivery stays direct), and the value assertion pins that the skipped branch observes
// the caller's destination unchanged.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf() u32 {
    @yield();
    return 42;
}

zfn mid(cond: bool, p: *u32) u32 {
    const r = zcall leaf();
    if (cond) return r;
    if (p.* != 7) return 99;
    return 0;
}

zfn outer(p: *u32) u32 {
    p.* = zcall mid(false, p);
    return 0;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var x: u32 = 7;
    const t = try @spawn(alloc, outer, .{&x});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) @panic("expected done");
    if (t.state.done != 0) @panic("outer returned wrong value");
    if (x != 0) @panic("direct result target wrote the skipped conditional return");
}

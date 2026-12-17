// A call result read by a conditional return and another path has multiple readers, so it is not
// delegated: `mid`'s `zcall leaf()` writes a caller-side stack slot. `outer`'s store destination is
// also a source reader, so it uses a caller-side stack slot too. The placement pin is `stack=2`,
// and the value assertion pins that the skipped branch observes the caller's destination unchanged.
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

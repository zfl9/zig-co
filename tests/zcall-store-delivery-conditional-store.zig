// A call result whose single reader is a store in a conditional body stays on the caller-side slot:
// a direct store delivery would make the callee write `p.*` at its return even when the branch
// skips the store. The placement pin is `direct=0 stack=1`, and the value assertion pins that the
// skipped branch leaves the destination unchanged.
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

zfn writer(cond: bool, p: *u32) u32 {
    const r = zcall idx(42);
    if (cond) {
        p.* = r;
    }
    return 0;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var x: u32 = 7;
    const t = try @spawn(alloc, writer, .{ false, &x });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) @panic("expected done");
    if (t.state.done != 0) @panic("writer returned wrong value");
    if (x != 7) @panic("store delivery wrote a skipped conditional destination");
}

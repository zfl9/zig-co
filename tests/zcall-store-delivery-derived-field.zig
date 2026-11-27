// A `zcall` result whose only consumer is a store through a local struct field. Expect: 42.
//
// The destination is `&s.x`: a field projection off an `alloc` the frame took. The projection stands
// where the source wrote it, but its base is storage the entry zone names on every drive, so the
// delivery derives the place again after the continuation label (`compileStoreDestination` answers
// `.rederived`) and hands the callee that address: `direct=1 stack=0`.
//
// The array spelling is `tests/zcall-store-delivery-derived-index.zig`; it stays on the caller-side
// slot because its place bottoms out in a load of a temporary the source wrote before the suspension.
// A projection off a constant address is the `...-global-target.zig` shape.
// Expect: 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

const Pair = struct { x: u32, y: u32 };

zfn store_through_field() u32 {
    var s: Pair = .{ .x = 0, .y = 0 };
    s.x = zcall idx(42);
    return s.x;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), store_through_field, .{});
    defer t.free(gpa.allocator());
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}

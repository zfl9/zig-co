// A `zcall` result stored through a local struct field. Expect: 42.
//
// The callee writes the caller-side result slot; the source store reads the slot and forms `&s.x`
// only in the caller tail behind the site's guard, so the placement is the entry-zone `.stack`
// slot (`stack=1`). The array spelling is `tests/zcall-store-delivery-derived-index.zig`; the
// global-field spelling is `...-global-field.zig`.
// Expect: 42.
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

const Pair = struct { x: u32, y: u32 };

zfn store_through_field() u32 {
    var s: Pair = .{ .x = 0, .y = 0 };
    s.x = zcall idx(42);
    return s.x;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), store_through_field, .{});
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}

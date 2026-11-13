// A `zcall` result whose only consumer is a store through a local struct field: the child writes a
// caller-side slot and the store copies it to `s.x`. Expect: 42.
//
// The array spelling is `tests/zcall-store-delivery-derived-index.zig`; this one goes through
// `struct_field_ptr`. Neither is special to the field or the index -- both are pointer
// *instructions* whose result stays where the source wrote it, so neither survives the resume and
// both take the caller-side slot (`direct=0 stack=1`). A projection off a constant address would
// be admitted instead; this one projects off an `alloc`.
// Expect: 42.
const std = @import("std");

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
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), store_through_field, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}

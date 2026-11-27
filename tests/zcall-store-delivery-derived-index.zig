// A `zcall` result whose only consumer is a store through an array element.
//
// The place is `&arr[1]`, and its instruction (`slice_elem_ptr`) bottoms out in a load of the
// temporary the source materialized for `arr`. A loaded value is not a place the delivery can
// derive again after the continuation label, so `compileDeliveryPlace` refuses it and the site
// keeps the caller-side slot: `direct=0 stack=1`.
//
// Contrast `tests/zcall-store-delivery-derived-field.zig` for a projection whose base needs no load
// (`direct=1`), `...-derived-param-cast.zig` for a cast over a parameter leaf, and
// `...-derived-index-runtime.zig` for the same load-bottomed place at a runtime index.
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

zfn store_through_index(arr: []u32) u32 {
    arr[1] = zcall idx(42);
    return arr[1];
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    var storage = [_]u32{ 0, 0, 0 };
    const t = try @spawn(gpa.allocator(), store_through_index, .{storage[0..]});
    defer t.free(gpa.allocator());
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (storage[1] != 42) return error.BadStore;
}

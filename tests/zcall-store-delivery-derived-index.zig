// A `zcall` result whose only consumer is a store through an array element: the callee writes a
// caller-side slot and the store copies it to `arr[1]`. Expect: 42.
//
// The place is `&arr[1]`, and its instruction (`slice_elem_ptr`) bottoms out in a load of the
// temporary the source materialized for `arr` before the suspension. The delivery derives a place
// again only when every step is a projection or a cast over storage this drive already names (see
// `storeDestinationOrigin` and `locationRederivesAtDeliveryPoint`); a loaded value is outside that,
// so this shape takes the caller-side slot: `direct=0 stack=1`.
//
// Contrast `tests/zcall-store-delivery-derived-field.zig`, the same "derived destination" spelling
// whose base is straight frame storage and is therefore `direct`, plus
// `tests/zcall-store-delivery-global-target.zig` for the constant-address answer, the two
// `param-target` cases for the parameter one, and `tests/zcall-store-delivery-prologue-stable.zig`
// for the frame-`alloc` one.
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
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (storage[1] != 42) return error.BadStore;
}

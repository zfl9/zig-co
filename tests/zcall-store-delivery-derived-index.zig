// A `zcall` result whose only consumer is a store through an array element: the child writes a
// caller-side slot and the store copies it to `arr[1]`. Expect: 42.
//
// The destination is a real instruction (`slice_elem_ptr`/`ptr_add`), not an invisible `.arg`, but
// it is laid down before the suspension while the delivery reads it after the continuation. A
// destination is admitted only when the delivery can name it at that point (see
// `storeDeliveryDestination`), so this shape takes the caller-side slot: `direct=0 stack=1`.
//
// Contrast `tests/zcall-store-delivery-derived-field.zig`, the other spelling of "derived
// destination", `tests/zcall-store-delivery-global-target.zig` for the constant-address arm, the two
// `param-target` cases for the parameter arm, and `tests/zcall-store-delivery-prologue-stable.zig`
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

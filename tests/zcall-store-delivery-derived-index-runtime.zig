// A `zcall` result whose only consumer is a store through a slice element indexed at runtime
// (`direct=0 stack=1`).
//
// The place is `&arr[i]`, and its instruction (`slice_elem_ptr`) bottoms out in a load of the
// temporary the source materialized for `arr`. A loaded value is not a place the delivery can
// derive again after the continuation label, so `compileDeliveryPlace` refuses it before the index
// is reached, and this site keeps the caller-side slot -- the same answer as the comptime-index
// shape `tests/zcall-store-delivery-derived-index.zig`. The step compiler still refuses a runtime
// index as a value the first drive computed; that guard is fail-closed for any place whose slice
// value is itself a root. No current AIR shape produces one (Sema materializes the slice for a write
// destination), so this case pins the load refusal and the index rule stays unpinned.
//
// Without this case a rule that replayed the slice temporary would still store 42 through the
// caller-side slot on the ordinary path and stay green.
//
// Contrast `...-derived-index.zig` (comptime index, also on the caller-side slot) and
// `...-rewritten-cell.zig` (a pointer local rewritten between two stores). Expect: 42.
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

zfn store_through_runtime_index(arr: []u32, i: usize) u32 {
    arr[i] = zcall idx(42);
    return arr[i];
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var storage = [_]u32{ 0, 0, 0 };
    const t = try @spawn(heap.allocator(), store_through_runtime_index, .{ storage[0..], 1 });
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (storage[1] != 42) return error.BadStore;
    if (storage[0] != 0 or storage[2] != 0) return error.WrongElement;
}

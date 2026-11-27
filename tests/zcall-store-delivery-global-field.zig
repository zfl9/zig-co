// A `zcall` result whose destination is a field of a global struct. Expect: 42.
//
// The frontend folds `&g.hits` into one interned constant pointer whose base is a `field` off the
// `g` nav, so the place is a `constant_or_abi_arg` root with no step: the admission never decodes a
// projection for it, and the predicate that admits it is `constAddressSurvivesResume`'s `field`
// arm -- the nav is
// not thread-local and the projection only adds a fixed byte offset, so the address is the same on
// every drive. The count line in `check-placement-reach.py` (`direct=1 stack=0`) is the pin: a
// refusal reads back through the caller-side slot and still stores 42, so the value cannot tell the
// two answers apart.
//
// Contrast `tests/zcall-store-delivery-global-target.zig`, which stores into the global itself and
// pins the bare `constant_or_abi_arg` root, and `...-derived-field.zig`, whose projection is an AIR
// instruction over a promoted local and therefore carries a `field_ptr` step.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct { hits: u32, note: u32 };
var g: Counter = .{ .hits = 0, .note = 0 };

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_global_field() u32 {
    g.hits = zcall idx(42);
    return g.hits;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    {
        const t = try @spawn(heap.allocator(), store_global_field, .{});
        defer t.free(heap.allocator());
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 42) return error.BadResult;
        if (g.hits != 42) return error.BadStore;
        if (g.note != 0) return error.WrongField;
    }
    // The same shape one task later, with the global reset: a constant address has nothing that
    // changes between drives, so the second delivery must land on the same field.
    g = .{ .hits = 0, .note = 0 };
    {
        const t = try @spawn(heap.allocator(), store_global_field, .{});
        defer t.free(heap.allocator());
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (g.hits != 42) return error.BadStoreAgain;
    }
}

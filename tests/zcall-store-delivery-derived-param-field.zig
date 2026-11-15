// A `zcall` result whose only consumer is a store through a field of a parameter: the handler-shaped
// write an adapter routine makes. Both stores stay on the caller-side slot (`direct=0 stack=2`).
// Expect: 3.
//
// The two zfns differ only in where the store sits -- once outside a loop and once inside a
// non-suspending loop -- so the parameter read is a plain reader in the first and a cycle reader in
// the second. It makes no difference: the destination is a `struct_field_ptr` whose base is a load
// from the temporary the source materialized for `p`, not the parameter itself. The delivery derives
// a place again only when every step is a projection or a cast over storage this drive already names
// (`locationRederivesAtDeliveryPoint`), and a loaded value is outside that, so this shape keeps the
// caller-side slot whatever the load's placement is.
//
// Contrast `tests/zcall-store-delivery-param-target.zig` and `...-param-target-loop.zig`, whose
// destinations are the parameter's value itself and are re-read at the delivery point, and
// `tests/zcall-store-delivery-derived-field.zig`, the same projection off a local `alloc`, whose
// base is straight frame storage and is therefore `direct`. The count line is the pin here: all
// three shapes compile and produce the right value on the slot path too, so the value assertions
// alone cannot tell the answers apart.
// Expect: 3.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct { hits: u32, misses: u32 };

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn bump_plain(p: *Counter) u32 {
    p.hits = zcall idx(3);
    return p.hits;
}

zfn bump_loop(p: *Counter, n: u32) u32 {
    var i: u32 = 1;
    while (i < n) : (i += 1) {
        p.hits = zcall idx(i);
    }
    return p.hits;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const alloc = gpa.allocator();
    var c: Counter = .{ .hits = 0, .misses = 0 };
    {
        const t = try @spawn(alloc, bump_plain, .{&c});
        while (t.state == .yielded) @resume(t, .{});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 3) return error.BadResult;
    }
    {
        // The loop starts at 1 and runs to `n == 4`, so the last store writes 3.
        const t = try @spawn(alloc, bump_loop, .{ &c, 4 });
        while (t.state == .yielded) @resume(t, .{});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 3) return error.BadResult;
    }
    if (c.hits != 3) return error.BadStore;
}

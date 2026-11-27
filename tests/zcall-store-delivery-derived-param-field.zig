// A `zcall` result whose only consumer is a store through a field of a parameter: the handler-shaped
// write an adapter routine makes. Both stores keep the caller-side slot (`direct=0 stack=2`).
//
// The destination is a `struct_field_ptr` whose base is a load of the temporary the source
// materialized for `p`. A loaded value is not a place the delivery can derive again after the
// continuation label, so `compileDeliveryPlace` refuses the load and both sites pay the entry-zone
// slot. The two zfns differ only in where the store sits -- once outside a loop and once inside a
// non-suspending loop -- so the parameter read is a plain reader in the first and a cycle reader in
// the second; the answer is the same either way.
//
// Contrast `tests/zcall-store-delivery-derived-field.zig`, the same projection off a local `alloc`
// whose base is straight frame storage (no load, `direct=1`), and
// `...-param-target.zig`/`...-param-target-loop.zig`, whose destinations are the parameter's value
// itself and need no load either. The count line is the pin here: every one of these shapes
// produces the right value on the slot path too, so the value assertions alone cannot tell the
// answers apart.
// Expect: 3.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct { hits: u32, misses: u32 };

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn bump_ordinary(p: *Counter) u32 {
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
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var c: Counter = .{ .hits = 0, .misses = 0 };
    {
        const t = try @spawn(alloc, bump_ordinary, .{&c});
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 3) return error.BadResult;
    }
    {
        // The loop starts at 1 and runs to `n == 4`, so the last store writes 3.
        const t = try @spawn(alloc, bump_loop, .{ &c, 4 });
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 3) return error.BadResult;
    }
    if (c.hits != 3) return error.BadStore;
}

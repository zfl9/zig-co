// A `zcall` result whose only consumer is a store through a field of a parameter: the handler-shaped
// write an adapter routine makes. Both stores stay `direct` (`direct=2 stack=0`).
//
// The two zfns differ only in where the store sits -- once outside a loop and once inside a
// non-suspending loop -- so the parameter read is a plain reader in the first and a cycle reader in
// the second. It makes no difference: the destination is a `struct_field_ptr` whose base is a load
// from the temporary the source materialized for `p`, so the replay is `field_ptr(temporary slot)` + `load`
// + `field_ptr(hits)`. The temporary qualifies because it has exactly one write, in the main body:
// after the prologue promotes it into the frame, every drive reads the value that write left there.
// In the loop case the frame placement was already forced for another reason (the loop carries the
// read across the suspension); the plain case is the one `delivery_cell` promotes.
//
// Contrast `tests/zcall-store-delivery-rewritten-cell.zig`, whose temporary is written twice and
// therefore keeps the caller-side slot, `...-param-target.zig` and `...-param-target-loop.zig`, whose
// destinations are the parameter's value itself and need no load, and `...-derived-field.zig`, the
// same projection off a local `alloc` whose base is straight frame storage. The count line is the pin
// here: every one of these shapes produces the right value on the slot path too, so the value
// assertions alone cannot tell the answers apart.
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
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const alloc = gpa.allocator();
    var c: Counter = .{ .hits = 0, .misses = 0 };
    {
        const t = try @spawn(alloc, bump_ordinary, .{&c});
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, .{});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 3) return error.BadResult;
    }
    {
        // The loop starts at 1 and runs to `n == 4`, so the last store writes 3.
        const t = try @spawn(alloc, bump_loop, .{ &c, 4 });
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, .{});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 3) return error.BadResult;
    }
    if (c.hits != 3) return error.BadStore;
}

// A `zcall` result whose only consumer is a store through a `@ptrCast` of a pointer parameter.
// Expect: 7.
//
// The destination is a `bitcast` over the parameter's `.arg`: a place whose leaf is the frame slot
// the call setup wrote, with a cast step on top. The delivery derives it again at the continuation,
// so the store lands in the caller's `Counter` and the delivery stays `direct` (the count line in
// `check-placement-reach.py` is the pin: `direct=1 stack=0`).
//
// Both halves of that answer are recorded where the place is admitted, before the prologue rewrites
// the source's operands: `rewriteStorage` re-points a parameter's `.arg` use at the load that reads
// its frame slot, so an emitter that decoded the place *again* would meet a `.load` -- a value, not a
// place -- and refuse it. This shape is what made the two halves one compiled step list: before it,
// the admission accepted the `.arg` leaf while the emitter met the load, so a valid program aborted.
// A `bitcast` over a place whose bottom is a load stays on the caller-side slot, exactly as
// `tests/zcall-store-delivery-derived-param-field.zig` and `...-derived-index.zig` do.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct { hits: u32 };

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_cast(p: *Counter) u32 {
    const q: *u32 = @ptrCast(p);
    q.* = zcall idx(7);
    return p.hits;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var c: Counter = .{ .hits = 0 };
    {
        const t = try @spawn(alloc, store_cast, .{&c});
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 7) return error.BadResult;
        if (c.hits != 7) return error.BadStore;
    }
    // The cancel phase pins the same answer from the other side: the callee's own `ret` is the
    // write, so a cancel that arrives while the callee is parked cannot take it back -- the guard
    // only cuts the caller's tail. The caller-side-slot answer would leave `c.hits` untouched,
    // because its copy is caller code behind the guard.
    c.hits = 0;
    {
        const t = try @spawn(alloc, store_cast, .{&c});
        defer t.free(alloc);
        if (t.state != .yielded) return error.WantParked;
        @cancel(t, {});
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .canceled) return error.WantCanceled;
        if (c.hits != 7) return error.CanceledStoreLost;
    }
}

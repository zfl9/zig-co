// A `zcall` result whose destination is a `bitcast` of a pointer parameter crashes the lowering.
//
// Symptom: `zig build-exe` aborts with `z_lowering ICE: a destination the admission did not admit
// reached the delivery point` (rc 134) while lowering `store_cast`. Mechanism: the delivery
// admission walks the destination place before the prologue runs, so the leaf it sees is the
// parameter's `.arg`; `rewriteStorage` then re-points that use at the load that reads the parameter's
// frame slot, and the emitter's second walk over the place meets a `.load` -- a spelling the
// admission never admitted, because a load is a value and not a place. The two halves of the decision
// therefore disagree about the same leaf, and the refusing arm turns a valid program into an ICE.
//
// A parameter's frame slot is a place the delivery can read at the delivery point (see
// `tests/zcall-store-delivery-param-target.zig`); a projection or cast over one is the same place
// with pure steps on top, so the answer is to compile the place where it is admitted instead of
// decoding it again at the emission point. Booked in `docs/open-issues.md`.
// Expect: 7.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Counter = struct { hits: u32 };

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_cast(p: *Counter) u32 {
    const q: *u32 = @ptrCast(p);
    q.* = zcall idx(7);
    return p.hits;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const alloc = gpa.allocator();
    var c: Counter = .{ .hits = 0 };
    const t = try @spawn(alloc, store_cast, .{&c});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 7) return error.BadResult;
    if (c.hits != 7) return error.BadStore;
}

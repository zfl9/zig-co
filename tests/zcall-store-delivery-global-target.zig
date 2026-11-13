// A `zcall` result whose only consumer is a store into a global: the child writes the global
// directly, so the placement stays `direct=1`. Expect: 42.
//
// The global's address is a link-time constant, so it is the same address in every drive. That is
// the whole of what `storeDestinationSurvivesResume` asks: the delivery reads the destination after
// the call site's continuation label, and a constant address still names the intended storage there.
// This case is the negative side of the `alloc`-only reading of that predicate -- nothing is
// promoted into the frame here, and no `rewriteStorage` moves the destination.
//
// The lowering log for this shape is `call-result-placement: total=1 direct=1`, and the count line
// is the observable rather than the value: a rule that demoted this shape would still store 42 into
// the caller-side slot and copy it afterwards, so the value alone cannot tell the two answers apart.
// The pin lives in `check-placement-reach.py`.
//
// Contrast `tests/zcall-store-delivery-derived-index.zig` and `...-derived-field.zig`, whose
// destinations are pointer *instructions* laid down before the suspension: those stay `direct=0
// stack=1`. `tests/zcall-store-delivery-threadlocal-target.zig` is the same spelling through
// `threadlocal var`, which the predicate refuses.
// Expect: 42.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_global() u32 {
    g = zcall idx(42);
    return g;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const t = try @spawn(gpa.allocator(), store_global, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (g != 42) return error.BadStore;
}

// A `zcall` result whose only consumer is a store into a global: the callee writes the global
// directly, so the placement stays `direct=1`. Expect: 42.
//
// The global's address is a link-time constant, so it is the same address in every drive. That is
// one of the three answers `compileStoreDestination` gives: the delivery reads the destination after
// the call site's continuation label, and a constant address still names the intended storage there.
// This case is the constant arm of that predicate -- nothing is promoted into the frame here, and no
// `rewriteStorage` moves the destination.
//
// The lowering log for this shape is `call-result-placement: total=1 direct=1`, and the count line
// is the observable rather than the value: a rule that demoted this shape would still store 42 into
// the caller-side slot and copy it afterwards, so the completed path's value alone cannot tell the
// two answers apart. The pin there lives in `check-placement-reach.py`.
//
// A cancel at the site cannot take the write back, and there is nothing to take back: `direct` hands
// the callee `&g` itself, so the callee's own return is the store. The cancel arm cuts the tail after
// the site, never a frame and never a write already made -- the rule
// `tests/cancel-cleanup-reads-result-location.zig` pins for a frame-slot destination, here on a
// link-time constant one. That phase is the second observable, and the only value assertion that
// separates the two answers: a demoted shape would copy its slot into `g` after the guard, and the
// cut would leave `g` at 0.
//
// Contrast `tests/zcall-store-delivery-derived-index.zig` and `...-derived-field.zig`, whose
// destinations are pointer *instructions* laid down before the suspension: those stay `direct=0
// stack=1`. `tests/zcall-store-delivery-threadlocal-target.zig` is the same spelling through
// `threadlocal var`, which the predicate refuses.
// Expect: 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_global() u32 {
    g = zcall idx(42);
    return g;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    {
        const t = try @spawn(heap.allocator(), store_global, .{});
        defer t.free(heap.allocator());
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 42) return error.BadResult;
        if (g != 42) return error.BadStore;
    }
    // The site is parked inside `idx` when the cancel arrives, so `idx` still takes its return, and
    // that return is the delivery. The caller never reaches the guard's cancel arm with a store of
    // its own to skip.
    g = 0;
    {
        const t = try @spawn(heap.allocator(), store_global, .{});
        defer t.free(heap.allocator());
        if (t.state != .yielded) return error.WantParked;
        @cancel(t, {});
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .canceled) return error.WantCanceled;
        if (g != 42) return error.CanceledStoreLost;
    }
}

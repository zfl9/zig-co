// A `zcall` result whose only consumer is a store through a parameter: the callee writes through the
// caller's pointer itself and the placement stays `direct=1`. Expect: 42.
//
// A store delivery is admitted only when the delivery can name its destination after the call site's
// continuation label (`compileStoreDestination` in `z_lowering.zig`). A parameter's `.arg` is not
// that address: the call setup stores the argument into the frame's parameter slot, and `airArg`
// lowers the `.arg` itself to `undef`. So the delivery re-reads the slot at the continuation
// instead (`Emitter.callResultLocation`), which is the parameter arm of that question -- the
// frame-`alloc` arm is
// `tests/zcall-store-delivery-prologue-stable.zig`, the constant-address arm is
// `tests/zcall-store-delivery-global-target.zig`, and the same destination inside a loop is
// `tests/zcall-store-delivery-param-target-loop.zig`.
//
// The lowering log for this shape is `call-result-placement: total=1 direct=1`, and the count line is
// the observable rather than the value: a rule that demoted this shape back to the caller-side slot
// would still store 42 through `p` on the slot path, so the completed path's value alone cannot tell
// the two answers apart. The pin lives in `check-placement-reach.py`.
//
// The cancel phase is the other observable for a store destination, and this case keeps the slot
// answer's shape (`tests/zcall-store-delivery-global-target.zig` pins the direct one): with `direct`
// The cancel phase is the other observable for a store destination: with `direct` the callee's own
// `ret` is the write, so a cancel that arrives while the callee is parked cannot take it back. The
// slot answer would leave `p.*` untouched, because the copy is caller code behind the guard -- exactly
// the pair `tests/zcall-store-delivery-global-target.zig` pins on a link-time constant destination.
// Both answers produce 42 on the completed path, so each phase needs its own assertion.
// Expect: 42.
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

zfn store_through_param(p: *u32) u32 {
    p.* = zcall idx(42);
    return p.*;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var x: u32 = 0;
    {
        const t = try @spawn(alloc, store_through_param, .{&x});
        defer t.free(alloc);
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 42) return error.BadResult;
        if (x != 42) return error.BadStore;
    }
    // The site is parked inside `idx` when the cancel arrives, so `idx` still takes its return, and
    // that return is the delivery: it writes through the pointer this drive re-read from the parameter
    // slot, before the caller's guard can cut anything.
    x = 0;
    {
        const t = try @spawn(alloc, store_through_param, .{&x});
        defer t.free(alloc);
        if (t.state != .yielded) return error.WantParked;
        @cancel(t, {});
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .canceled) return error.WantCanceled;
        if (x != 42) return error.CanceledStoreLost;
    }
}

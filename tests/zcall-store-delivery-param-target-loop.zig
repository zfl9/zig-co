// A `zcall` result whose only consumer is a store through a parameter, inside a loop that does not
// yield: the callee writes the caller's destination itself and the placement stays `direct=1`.
// Expect: 2.
//
// The destination is a parameter's `.arg`, which is neither a frame `alloc` nor an interned constant
// address, so the delivery cannot read the address the source wrote before the suspension: `airArg`
// lowers that instruction to `undef`. What the delivery does instead is re-read the frame's parameter
// slot after the call site's continuation label (see `compileStoreDestination` and
// `Emitter.callResultLocation`). The slot is frame storage the call setup wrote before the first
// drive, so the read names the caller's pointer on every drive.
//
// The loop is load-bearing: a drive that resumes at the `zcall`'s continuation enters inside the
// loop, so the loop's preheader load has not run on the path that reaches the parameter reader and the
// reader falls back to the prologue (`param-load-placement ... reason=anchor-crosses-suspend`). That makes
// this the shape where a parameter load was already prologue-derived
// before the delivery could re-read, which is why the count line is the pin rather than the value: a
// rule that placed the result in the caller-side slot would still produce 2, and only
// `call-result-placement: total=1 direct=1 stack=0` together with the absence of a stack alloca
// (frame_bytes stay 0) separates the two answers. The trip count is a runtime parameter so the loop
// cannot be unrolled away.
//
// Contrast `tests/zcall-store-delivery-param-target.zig`, the same destination outside a loop, where
// the parameter's only other reader sits at its own position; the delivery re-read is what makes both
// shapes `direct`, and neither depends on where `rewriteStorage` places a load.
// Expect: 2.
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

zfn store_loop(p: *u32, n: u32) u32 {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        p.* = zcall idx(i);
    }
    return p.*;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var x: u32 = 0;
    const t = try @spawn(heap.allocator(), store_loop, .{ &x, 3 });
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    // The last iteration writes 2 and the loop exits on `i == 3`.
    if (t.state.done != 2) return error.BadResult;
    if (x != 2) return error.BadStore;
}

// Booked bug: a direct store delivery moves the store before caller instructions that stand
// between the call site and the store. `r` has one laid-down reader (`p.* = r`) after `p.* = 10`,
// so the callee writes `p = 42` at its return and the filled `p.* = r` store is dropped; the later
// `p.* = 10` wins. Expected `x == 42`; observed `x == 10`.
//
// Reproduce with the stage3 binary built at source stamp
// 30b3d8b472112dafb21f8c6af4fe4424b95b8411a9fcd3d7332a101456fcc943:
//   ./work/run-bug.sh bug-zcall-store-delivery-ordered-store
// reports RUNFAIL (`error.BadStore`). The placement event is
// `call-result-placement: total=1 direct=1 stack=0 frame=0`.
//
// Repair route: same as the conditional-store exhibit -- direct targets require the reader to be
// the next laid-down instruction after the call in the same body; otherwise use the caller-side slot.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn writer(p: *u32) u32 {
    const r = zcall idx(42);
    p.* = 10;
    p.* = r;
    return 0;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    var x: u32 = 0;
    const t = try @spawn(alloc, writer, .{&x});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) @panic("expected done");
    if (x != 42) @panic("store delivery reordered past an intervening store");
}

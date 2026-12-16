// Booked bug: a direct store delivery writes the destination when the callee returns, not at the
// skipped store's position. `r` has one laid-down reader (`p.* = r`) inside the `if` body, so
// `collectCallResults` admits the `.store` target and the callee writes `p.*` unconditionally even
// when `cond` is false. Expected `x == 7`; observed `x == 42`.
//
// Reproduce with the stage3 binary built at source stamp
// 30b3d8b472112dafb21f8c6af4fe4424b95b8411a9fcd3d7332a101456fcc943:
//   ./work/run-bug.sh bug-zcall-store-delivery-conditional-store
// reports RUNFAIL (`error.BadStore`). The placement event is
// `call-result-placement: total=1 direct=1 stack=0 frame=0`.
//
// Repair route: require a direct target's reader to execute on the call's done path (the next
// laid-down instruction in the same body, skipping records that emit no code); otherwise keep the
// reader on the caller-side slot and lay the store down at its own position.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn writer(cond: bool, p: *u32) u32 {
    const r = zcall idx(42);
    if (cond) {
        p.* = r;
    }
    return 0;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    var x: u32 = 7;
    const t = try @spawn(alloc, writer, .{ false, &x });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) @panic("expected done");
    if (x != 7) @panic("store delivery wrote a skipped conditional destination");
}

// Booked bug: a direct `.result` target writes the caller's result location when the callee
// returns even though the `ret` reader is in a conditional child body. `mid`'s `leaf` call result
// has one laid-down reader (`return r` inside `if (cond)`), so the callee writes `mid`'s result
// pointer (`p`, supplied by `outer`'s direct store delivery) unconditionally. With `cond == false`
// the false path observes `p` already changed to 42 and returns 99 instead of 0.
//
// Reproduce with the stage3 binary built at source stamp
// 30b3d8b472112dafb21f8c6af4fe4424b95b8411a9fcd3d7332a101456fcc943:
//   ./work/run-bug.sh bug-zcall-result-conditional-return
// reports RUNFAIL (`error.BadStore`); both call sites report `direct=1`.
//
// Repair route: the same execution-point admission as the store-target exhibits; a direct `.result`
// target is valid only when the `ret` reader executes immediately on the call's done path.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf() u32 {
    @yield();
    return 42;
}

zfn mid(cond: bool, p: *u32) u32 {
    const r = zcall leaf();
    if (cond) return r;
    if (p.* != 7) return 99;
    return 0;
}

zfn outer(p: *u32) u32 {
    p.* = zcall mid(false, p);
    return 0;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    var x: u32 = 7;
    const t = try @spawn(alloc, outer, .{&x});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) @panic("expected done");
    if (t.state.done != 0) @panic("outer returned wrong value");
    if (x != 0) @panic("direct result target wrote the skipped conditional return");
}

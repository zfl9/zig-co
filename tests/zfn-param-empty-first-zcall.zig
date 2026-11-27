// The single-valued first parameter through `zcall`: the child frame carries a slot only for `x`,
// and the child-call setup advances its slot cursor independently of the declared argument position,
// so the `Empty` parameter cannot shift `x` out of param slot 0. The call itself carries only the
// hidden triple; the callee's prologue reads `x` from its own frame, and the value survives the
// callee's suspension there. A resume re-enters at the continuation label and does not re-run the
// setup, so there is no caller-side reload to cover.
// Coverage: child-call setup skips the slot-less parameter, the callee reads it back from slot 0,
// and the value survives a suspend/resume cycle.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

zfn headEmpty(e: Empty, x: u32) u32 {
    _ = @yield();
    _ = e;
    return x + 1;
}

zfn caller() u32 {
    return zcall headEmpty(Empty{}, 10);
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}

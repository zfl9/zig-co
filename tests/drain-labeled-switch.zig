const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A labeled switch inside a defer body. The defer is cloned into the cancel drain of the zcall
// below, and the drain copy of the `loop_switch_br` is a member of a body no container
// references. The frame-slot collection enumerates the survey's bodies -- a drain is one of them
// -- so the drain's switch gets the operand slot its head store and its `switch_dispatch` share,
// and the cancel road runs the whole `continue :switch` cycle. Before that enumeration the
// function was declined whole (`z lowering pass could not lower zcall: body-walk-loop-switch-slot`, debug
// `decline step=body-walk-loop-switch-slot`), because the main-body-rooted collection never saw the
// drain.
const Phase = enum { a, b };
var g_tail: u32 = 0;
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn worker(v: u32) u32 {
    defer {
        sw: switch (@as(Phase, .a)) {
            .a => continue :sw .b,
            .b => g_tail += 1,
        }
    }
    const r = zcall leaf(v);
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{5});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
    // The drain runs on the cancel arm, so the switch has to walk both arms there: `.a` hands its
    // operand back through the slot, and the body reached that way raises the counter once.
    if (g_tail != 1) return error.DrainSwitchSkipped;
}

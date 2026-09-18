const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// V71 graduated: @bitCast snapshot across a suspend (const bits = @as(u32, @bitCast(f))),
// where f is rewritten to 9.0 before the suspend -- snapshot semantics: bits = @bitCast(5.0) = 0x40A00000.
// History: V69 silently produced a wrong value; V70 rejected it; V71 fixed both (full no-op coerce
// chain reload coverage
// prevents a ZFN dead-track crash, plus the bitcast/as_node recognizer arm) and promotion took effect.

// V70 closeout graduated: @bitCast snapshot across a suspend (const bits = @as(u32, @bitCast(f))),
// where f is rewritten before the suspend -- graceful compile-time reject (snapshot violation).
// History: V69 once hit a guard failure on the replay path whose message was destroyed by a wrong
// error branch -> a dangling
// entry -> InternPool assert (rc=134); V69 fixed both (zDiscardSemaErr plus the chain
// recognizer value transform) to reach a graceful reject. V70 unified the dep guard on the Full
// form and closed this shape.
z_fn job() u32 {
    var f: f32 = 5.0;
    const bits = @as(u32, @bitCast(f));
    f = 9.0;
    _ = @yield();
    return bits;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const expected: u32 = 1084227584;
    if (rt.state.done != expected) {
        std.debug.print("FAIL bitcast-snapshot: got {d} want 1084227584\n", .{rt.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok bitcast-snapshot: {d}\n", .{rt.state.done});
}

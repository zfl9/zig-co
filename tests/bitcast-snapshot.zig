const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// V71 graduated: @bitCast snapshot across a suspend (const bits = @as(u32, @bitCast(f))),
// where f is rewritten to 9.0 before the suspend -- snapshot semantics: bits = @bitCast(5.0) = 0x40A00000.
// History: V69 silently produced a wrong value; V70 rejected it; V71 fixed both (full no-op coerce
// chain reload coverage
// prevents a ZFN dead-track crash, plus the bitcast/as_node recognizer arm) and the spill took effect.

// V70 closeout graduated: @bitCast snapshot across a suspend (const bits = @as(u32, @bitCast(f))),
// where f is rewritten before the suspend -- graceful compile-time reject (snapshot violation).
// History: V69 once hit a guard failure on the replay path whose message was destroyed by a wrong
// error branch -> a dangling
// entry -> InternPool assert (rc=134); V69 fixed both (zDiscardSemaErr plus the chain
// recognizer value transform) to reach a graceful reject. V70 unified the dep guard on the Full
// form and closed this shape.
zfn job() u32 {
    var f: f32 = 5.0;
    const bits = @as(u32, @bitCast(f));
    f = 9.0;
    _ = @yield();
    return bits;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const expected: u32 = 1084227584;
    if (task.state.done != expected) {
        std.debug.print("FAIL bitcast-snapshot: got {d} want 1084227584\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok bitcast-snapshot: {d}\n", .{task.state.done});
}

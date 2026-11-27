const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// What a cancel cleanup reads when it names the local a zcall assigns. The answer is not one value:
// it is whatever the site's result location held when the site paused, and which write reached it
// depends on who performs the delivery.
//
// The delivery is the callee's terminal `ret`, and the cancel arm never touches it: it cuts the
// code after the site, not any frame. So the location's contents are one of two things.
//
//   * The chain's first `ret` that actually delivers. A leaf always runs its return -- cancel is
//     cooperative, it only sets `task.canceling` and drives -- so a site whose callee is a leaf, or
//     a compositor that forwards the call result straight out, finds this drive's result there.
//   * The previous write. A compositor whose own `ret` delivers a computed value never reaches that
//     `ret` on the cancel arm (the arm branches to the cleanup and then to the function exit), so
//     the location keeps the value written before the call. Nothing overwrites it with undef.
//
// Both shapes are asserted here because they are one rule seen from two ends: the frame is never
// "cut", and a delivery that does not run leaves the bytes alone. `tests/cancel-defer-unwind.zig`
// pins the tail half of the same guard; this case pins what the environment the cleanup observes
// holds, which is the part a reader of the spec cannot derive from "the tail is cut".
var g_forwarded: u32 = 0;
var g_computed: u32 = 0;
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
// A compositor that hands its callee's result straight out: the caller's location is written by
// `leaf`, before this body's own guard runs.
zfn forwarded(v: u32) u32 {
    return zcall leaf(v);
}
// A compositor that computes a value: its `ret` delivery is the write, and the cancel arm on its
// own site never reaches it.
zfn computed(v: u32) u32 {
    const r = zcall leaf(v);
    return r + 100;
}
zfn worker_forwarded(v: u32) u32 {
    var x: u32 = 7;
    defer g_forwarded += x;
    x = zcall forwarded(v);
    return x;
}
zfn worker_computed(v: u32) u32 {
    var x: u32 = 7;
    defer g_computed += x;
    x = zcall computed(v);
    return x;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    {
        const task = try @spawn(alloc, worker_forwarded, .{5});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParkedForwarded;
        @cancel(task, .{});
        while (task.state == .yielded) @resume(task, .{});
        if (task.state != .canceled) return error.WantCanceledForwarded;
    }
    {
        const task = try @spawn(alloc, worker_computed, .{5});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParkedComputed;
        @cancel(task, .{});
        while (task.state == .yielded) @resume(task, .{});
        if (task.state != .canceled) return error.WantCanceledComputed;
    }
    // `leaf` delivered 6 (v + 1) through the forwarding compositor, so the cleanup read this drive's
    // result. The computed compositor never ran its own delivery, so its caller's location still
    // holds the pre-call 7 -- not undef, and not the dead 106 the cancelling compositor would have
    // written had it continued.
    if (g_forwarded != 6) return error.ForwardedCleanupSawWrongValue;
    if (g_computed != 7) return error.ComputedCleanupLostPreCallValue;
    std.debug.print("ok cancel-cleanup-reads-result-location: forwarded={d} computed={d}\n", .{
        g_forwarded, g_computed,
    });
}

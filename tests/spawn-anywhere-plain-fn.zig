const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [primitives everywhere] @spawn/@resume/@cancel are ordinary primitives (spec: their availability
// column reads "anywhere"), so they are legal in a plain helper function, not just in `main` and not
// only inside a z_fn. This pins that at a non-root call depth, where assuming some z_fn-only
// mechanism would be easy: `drive_one` creates and drives a task, `cancel_one` creates one and
// cancels it while it is parked, and neither is a z_fn itself.
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 3;
}
fn drive_one(alloc: std.mem.Allocator, v: u32) !u32 {
    const rt = try @spawn(alloc, leaf, .{v});
    while (rt.state == .yielded) @resume(rt, .{});
    return rt.state.done;
}
fn cancel_one(alloc: std.mem.Allocator) !void {
    const rt = try @spawn(alloc, leaf, .{9});
    if (rt.state != .yielded) return error.WantParkedChild;
    @cancel(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const got = try drive_one(gpa, 4);
    if (got != 12) {
        std.debug.print("FAIL drive_one: got {d} want 12\n", .{got});
        return error.ValueMismatch;
    }
    try cancel_one(gpa);
    std.debug.print("ok spawn-anywhere-plain-fn: {d} canceled\n", .{got});
}

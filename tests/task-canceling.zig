// Boundary survey bnd-task-canceling: @task() takes a pointer and reads canceling (no cancel drive;
// both paths are false).
// Conclusion (2026-09-05): the reject point is in the pass (z_task pseudo-instruction across blocks,
// whole-function TODO);
// PASS after keep-body (@task becomes a rejoin-arm materialized def, covered naturally; the cancel
// drive path is covered by canceled-final and friends).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    const t = @task();
    if (t.canceling) return 999;
    z_call leaf(1);
    if (t.canceling) return 888;
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

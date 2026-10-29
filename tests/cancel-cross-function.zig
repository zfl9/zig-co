// Cancellation driven from another function: the task pointer arrives as a parameter, so
// the driver resolves the lowered zfn from the task value alone (the entry the spawn stored) and
// never needs the spawn chain in scope.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const TaskPtr = *@Task();
zfn worker(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
fn stopper(t: TaskPtr) void {
    @cancel(t, .{});
    while (t.state == .yielded) @resume(t, .{});
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{@as(u32, 41)});
    stopper(t);
    if (t.state != .canceled) return error.WantCanceled;
    std.debug.print("ok: cross-function cancel\n", .{});
}

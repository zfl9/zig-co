const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
// A void-returning leaf; the child's result type sets the container's result type here.
z_fn leaf(v: u32) void {
    _ = @yield();
    _ = v;
}
// The call site sits in the then-arm while the else-arm only returns. A void result has no
// payload, so the suspension-free road must leave through done rather than demand a delivery
// constant it cannot have (the acceptance line requires legal programs to compile). Matrix
// case: if-one-arm-return--void, whose suspension-free section used to trip the gate assertion.
z_fn worker(flag: bool) void {
    if (flag) {
        return z_call leaf(1);
    }
    return {};
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // Drive both roads: the arm with the call site suspends once, the suspension-free arm finishes at once.
    const with_suspend = try @spawn(alloc, worker, .{true});
    while (with_suspend.state == .yielded) @resume(with_suspend, .{});
    if (with_suspend.state != .done) return error.WantDone;
    const without_suspend = try @spawn(alloc, worker, .{false});
    while (without_suspend.state == .yielded) @resume(without_suspend, .{});
    if (without_suspend.state != .done) return error.WantDone;
}

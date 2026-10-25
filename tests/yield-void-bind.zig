const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// V72 graduated: the @yield() return value can be bound (it returns void_value -- the empty body break of
// suspend_block). Semantics: @yield() is a void expression; it can be bound but not consumed.
z_fn job() u32 {
    const x = @yield();
    _ = x;
    return 5;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 5) {
        std.debug.print("FAIL yield-void-bind: {d}\n", .{rt.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok yield-void-bind: {d}\n", .{rt.state.done});
}

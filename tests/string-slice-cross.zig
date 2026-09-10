const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = error{ BadA, BadB }!u16;
    pub const ResumeArg = struct {};
};
z_fn which(take_first: bool) []const u8 { _ = @yield(); return if (take_first) "alpha" else "beta"; }
// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn worker() error{ BadA, BadB }!u16 {
    const a = z_call which(true);
    _ = @yield();
    const b = z_call which(false);
    if (!std.mem.eql(u8, a, "alpha")) return error.BadA;
    if (!std.mem.eql(u8, b, "beta")) return error.BadB;
    return @intCast(a.len * 10 + b.len);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if ((try rt.state.done) != 54) return error.Want54;
}

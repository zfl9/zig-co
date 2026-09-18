const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Vector VALUE across a suspend (not a `var @Vector`, which was already green). Built from a
// runtime local so Sema cannot fold it, and the source is mutated after the value is formed,
// so the vector bytes must really be captured.
z_fn job() u32 {
    var a: u32 = 10;
    const v: @Vector(4, u32) = .{ a, a + 1, a + 2, a + 3 };
    a = 99;
    _ = @yield();
    return v[0] + v[3];
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa_state.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 23) {
        std.debug.print("FAIL vec-value-cross: got {d} want 23\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok vec-value-cross: {d}\n", .{got});
}

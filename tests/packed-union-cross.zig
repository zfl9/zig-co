const std = @import("std");
// Probe: packed union field read across a suspend (u32/f32 sharing a 32-bit layout; field access is
// a bitcast chain).
// Expect: the normal 7.
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
const PU = packed union { a: u32, b: f32 };
z_fn job() u32 {
    const u: PU = .{ .a = 7 };
    _ = @yield();
    return u.a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 7) {
        std.debug.print("FAIL p02-packed-union-cross: got {d} want 7\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p02-packed-union-cross: {d}\n", .{got});
}

const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// extern struct field snapshot across a suspend plus a write (alignment and layout differ from a
// plain struct).
// Expect: 3005 (3*1000+5).
const E = extern struct { a: u32, b: u16 };
z_fn job() u32 {
    var e: E = .{ .a = 5, .b = 3 };
    const v = e.b;
    e.b = 9;
    _ = @yield();
    return v * 1000 + e.a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 3005) {
        std.debug.print("FAIL extern-struct-cross: got {d} want 3005\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok extern-struct-cross: {d}\n", .{got});
}


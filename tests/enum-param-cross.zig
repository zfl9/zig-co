const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// enum value parameter plus a switch constant mapping across a suspend.
// Expect: 42 (fast -> 2*21).
const Mode = enum { fast, slow };
z_fn job(m: Mode) u32 {
    const k: u32 = switch (m) {
        .fast => 2,
        .slow => 21,
    };
    _ = @yield();
    return k * 21;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{Mode.fast});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL enum-param-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok enum-param-cross: {d}\n", .{got});
}

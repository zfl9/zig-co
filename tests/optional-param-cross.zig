// [V75] Optional value parameter plus an orelse unwrap binding across a suspend.
// Mechanism: same as errunion-param -- the orelse block result enters a snapshot slot (a value snapshot).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A ?u32 value parameter (an optional value, not a pointer) unwrapped with orelse across a suspend.
// Expect: 6 (5+1).
z_fn job(e: ?u32) u32 {
    const v = e orelse 0;
    _ = @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{@as(?u32, 5)});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 6) {
        std.debug.print("FAIL optional-param-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok optional-param-cross: {d}\n", .{got});
}

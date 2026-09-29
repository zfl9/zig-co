const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// z_call inside an `inline while` body driven by a comptime-var counter.
// Expect: 1*10+2*10+3*10 = 60.
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
z_fn job() u32 {
    var res: u32 = 0;
    comptime var i: u32 = 1;
    inline while (i <= 3) : (i += 1) {
        res += z_call leaf(i);
    }
    return res;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 60) {
        std.debug.print("FAIL probe-inline-while-zcall: got {d} want 60\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok probe-inline-while-zcall: {d}\n", .{got});
}

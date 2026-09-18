const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @ptrCast same-width reinterpret (u32 -> u8 LE low byte) with a deref across a suspend.
// Expect: 52 (0x34=52, x86_64 little endian).

z_fn job() u32 {
    var x: u32 = 0x1234;
    const p: *u8 = @as(*u8, @ptrCast(&x));
    _ = @yield();
    return p.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 52) {
        std.debug.print("FAIL ptrcast-cross: got {d} want 52\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ptrcast-cross: {d}\n", .{got});
}
